using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Sample.Infrastructure;
using InfrastructureExtensions = Sample.Infrastructure.Extensions;

namespace Sample.Tests.Integration;

/// <summary>
/// The database health check behind /health (readiness). It must report Healthy when the
/// database is reachable and Unhealthy when it is not, so smoke tests and probes catch it.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class SampleHealthCheckTests(DatabaseFixture db)
{
    [Fact]
    public async Task DatabaseCheck_IsHealthy_WhenDatabaseIsReachable()
    {
        var report = await RunHealthChecksAsync(db.ConnectionString);

        report.Entries["sample-db"].Status.ShouldBe(HealthStatus.Healthy);
        report.Entries["sample-db"].Tags.ShouldContain("ready");
    }

    [Fact]
    public async Task DatabaseCheck_IsUnhealthy_WhenDatabaseIsUnreachable()
    {
        // Port 1 on localhost: nothing listens, so the connection fails fast.
        const string unreachable = "Server=127.0.0.1,1;Database=x;User ID=sa;Password=x;" +
                                   "TrustServerCertificate=True;Connect Timeout=2";

        var report = await RunHealthChecksAsync(unreachable);

        report.Entries["sample-db"].Status.ShouldBe(HealthStatus.Unhealthy);
    }

    private static async Task<HealthReport> RunHealthChecksAsync(string connectionString)
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                [$"ConnectionStrings:{InfrastructureExtensions.ConnectionStringName}"] = connectionString,
            })
            .Build();

        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(configuration);
        services.AddLogging();
        services.AddSampleInfrastructure();

        await using var provider = services.BuildServiceProvider();
        var healthChecks = provider.GetRequiredService<HealthCheckService>();
        return await healthChecks.CheckHealthAsync(TestContext.Current.CancellationToken);
    }
}
