using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Sample.Application;
using Sample.Domain.Entities;
using Microsoft.FeatureManagement;
using InfrastructureExtensions = Sample.Infrastructure.Extensions;
using Sample.Public;

namespace Sample.Tests.Integration;

/// <summary>
/// Resolves <see cref="ISampleService"/> through the module's real DI registration
/// and reads from the database, so the full path (DI, EF Core, Mapster mapping) runs.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class SampleServiceTests(DatabaseFixture db)
{
    [Fact]
    public async Task GetSampleItemAsync_ReturnsMappedDto_ForExistingItem()
    {
        var ct = TestContext.Current.CancellationToken;
        var item = new SampleItem
        {
            Id = Guid.NewGuid(),
            Name = "Service test item",
            CreatedAt = DateTimeOffset.UtcNow,
        };
        await using (var ctx = db.CreateDbContext())
        {
            ctx.SampleItems.Add(item);
            await ctx.SaveChangesAsync(ct);
        }

        await using var provider = BuildServiceProvider();
        await using var scope = provider.CreateAsyncScope();
        var service = scope.ServiceProvider.GetRequiredService<ISampleService>();

        var dto = await service.GetSampleItemAsync(item.Id, ct);

        dto.ShouldNotBeNull();
        dto.Id.ShouldBe(item.Id);
        dto.Name.ShouldBe(item.Name);
        // SQL Server datetimeoffset stores 100 ns precision, the same as DateTimeOffset.
        dto.CreatedAt.ShouldBe(item.CreatedAt);
    }

    [Fact]
    public async Task GetSampleItemAsync_ReturnsNull_ForUnknownId()
    {
        await using var provider = BuildServiceProvider();
        await using var scope = provider.CreateAsyncScope();
        var service = scope.ServiceProvider.GetRequiredService<ISampleService>();

        var dto = await service.GetSampleItemAsync(Guid.NewGuid(), TestContext.Current.CancellationToken);

        dto.ShouldBeNull();
    }

    private ServiceProvider BuildServiceProvider()
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                [$"ConnectionStrings:{InfrastructureExtensions.ConnectionStringName}"] = db.ConnectionString,
            })
            .Build();

        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(configuration);
        services.AddFeatureManagement();
        services.AddSampleApplication();
        return services.BuildServiceProvider(validateScopes: true);
    }
}
