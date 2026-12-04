using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Sample.Infrastructure.Persistence;

namespace Sample.Infrastructure;

public static class Extensions
{
    extension(IServiceCollection services)
    {
        public IServiceCollection AddSampleInfrastructure()
        {
            services.AddDbContext<SampleDbContext>((sp, options) =>
                options.UseSqlServer(GetConnectionString(sp)));

            services.AddDbContextFactory<SampleDbContext>((sp, options) =>
                options.UseSqlServer(GetConnectionString(sp)), ServiceLifetime.Scoped);

            // Readiness: /health fails when the app cannot reach its database.
            // It has no "live" tag, so /alive (liveness) does not depend on the database
            // and a database outage does not restart the app.
            services.AddHealthChecks()
                .AddDbContextCheck<SampleDbContext>("sample-db", tags: ["ready"]);

            return services;
        }
    }

    // One name everywhere: Aspire injects it locally; Azure sets ConnectionStrings__appdb.
    public const string ConnectionStringName = "appdb";

    private static string GetConnectionString(IServiceProvider sp) =>
        sp.GetRequiredService<IConfiguration>().GetConnectionString(ConnectionStringName)
        ?? throw new InvalidOperationException($"Connection string '{ConnectionStringName}' is not configured.");
}
