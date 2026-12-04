using DotNet.Testcontainers.Builders;
using Microsoft.EntityFrameworkCore;
using Sample.Infrastructure.Persistence;
using Testcontainers.MsSql;

namespace Sample.Tests.Integration;

/// <summary>
/// Spins up a real SQL Server container once per test collection and provides a
/// freshly-migrated <see cref="SampleDbContext"/> to each test.
/// </summary>
public sealed class DatabaseFixture : IAsyncLifetime
{
    // SQL Server 2022: the 2025 image crashed at startup in about 1 of 3 runs under Testcontainers.
    private readonly MsSqlContainer _container = new MsSqlBuilder("mcr.microsoft.com/mssql/server:2022-latest")
        .WithCleanUp(true)
        .Build();

    public string ConnectionString => _container.GetConnectionString();

    public SampleDbContext CreateDbContext()
    {
        var options = new DbContextOptionsBuilder<SampleDbContext>()
            .UseSqlServer(_container.GetConnectionString())
            .Options;

        return new SampleDbContext(options);
    }

    public async ValueTask InitializeAsync()
    {
        await _container.StartAsync();

        // Apply the real migrations, the same path the MigrationService uses.
        await using var ctx = CreateDbContext();
        await ctx.Database.MigrateAsync();
    }

    public async ValueTask DisposeAsync()
    {
        await _container.DisposeAsync();
    }
}

[CollectionDefinition(Name)]
public sealed class DatabaseCollection : ICollectionFixture<DatabaseFixture>
{
    public const string Name = "Database";
}
