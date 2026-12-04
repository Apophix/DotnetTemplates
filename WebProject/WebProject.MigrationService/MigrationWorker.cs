using Common.Library.DevSeeder;
using Microsoft.EntityFrameworkCore;

namespace WebProject.MigrationService;

public partial class MigrationWorker : BackgroundService
{
    private readonly IServiceProvider _serviceProvider;
    private readonly IHostApplicationLifetime _applicationLifetime;
    private readonly IHostEnvironment _environment;
    private readonly ILogger<MigrationWorker> _logger;

    public MigrationWorker(IServiceProvider serviceProvider, IHostApplicationLifetime applicationLifetime,
        IHostEnvironment environment, ILogger<MigrationWorker> logger)
    {
        _environment = environment;
        _serviceProvider = serviceProvider;
        _applicationLifetime = applicationLifetime;
        _logger = logger;
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await RunMigrationsAndSeedersAsync(stoppingToken);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            // A non-zero exit code tells Aspire (WaitForCompletion) and CI that migrations failed,
            // so the API does not start against a database without the schema.
            _logger.LogCritical(ex, "Database migration failed");
            Environment.ExitCode = 1;
        }
        finally
        {
            // shut down the application once migrations are complete (or have failed)
            _applicationLifetime.StopApplication();
        }
    }

    private async Task RunMigrationsAndSeedersAsync(CancellationToken stoppingToken)
    {
        using var scope = _serviceProvider.CreateScope();

        var dbContexttypes = AppDomain.CurrentDomain.GetAssemblies()
            .SelectMany(assembly => assembly.GetTypes())
            .Where(type => type is { IsClass: true, IsAbstract: false } && type.IsSubclassOf(typeof(DbContext)));

        foreach (var contextType in dbContexttypes)
        {
            if (scope.ServiceProvider.GetService(contextType) is not DbContext dbContext)
            {
                LogCouldNotResolveDbcontextOfTypeDbcontexttype(contextType.FullName ?? "Unknown Context Type");
                continue;
            }

            await dbContext.Database.MigrateAsync(stoppingToken);
        }

        // Test data and test accounts: Development and Staging only. Never in Production.
        if (!_environment.IsDevelopment() && !_environment.IsStaging())
        {
            _logger.LogInformation("Skipping data seeders in the {Environment} environment",
                _environment.EnvironmentName);
            return;
        }

        // Seeders come from DI: register each one as
        // services.AddScoped<IDevDataSeeder, MySeeder>() in the module's Add{Module}Infrastructure().
        // They run in registration order.
        foreach (var seeder in scope.ServiceProvider.GetServices<IDevDataSeeder>())
        {
            _logger.LogInformation("Running data seeder {SeederType}", seeder.GetType().Name);
            await seeder.SeedTestDataAsync(stoppingToken);
        }
    }

    [LoggerMessage(LogLevel.Warning, "Could not resolve DbContext of type {DbContextType}")]
    partial void LogCouldNotResolveDbcontextOfTypeDbcontexttype(string DbContextType);
}