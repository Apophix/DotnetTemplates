using System.Net.Sockets;
using Microsoft.Extensions.Configuration;

var builder = DistributedApplication.CreateBuilder(args);

// ── Seq ───────────────────────────────────────────────────────────────────
// Only host Seq if a local instance isn't already running on the default port.
// Set "SkipSeq" (user secrets) or the ASPIRE_SKIP_SEQ env var to true or 1 to never host it.
const int seqDefaultPort = 5341;
var skipSeq = IsSet(builder.Configuration["SkipSeq"]) || IsSet(builder.Configuration["ASPIRE_SKIP_SEQ"]);
var seq = skipSeq || IsPortInUse(seqDefaultPort)
    ? null
    : builder.AddSeq("seq")
             .WithLifetime(ContainerLifetime.Persistent);

// ── Database ──────────────────────────────────────────────────────────────
// SQL Server, to match Azure SQL in the deployed environments.
// The database name "appdb" is also the connection string name the app reads
// (Sample.Infrastructure.Extensions.ConnectionStringName). Keep them the same.
var database = builder.AddSqlServer("sqlserver")
                      .WithLifetime(ContainerLifetime.Persistent)
                      .WithDataVolume()
                      .AddDatabase("appdb");

// ── Services ──────────────────────────────────────────────────────────────
var migrations = builder.AddDotnetProject("webproject-migrationservice",
        "../WebProject.MigrationService/WebProject.MigrationService.csproj")
    .WaitFor(database)
    .WithReference(database);

var api = builder.AddDotnetProject("api", "../WebProject.Api/WebProject.Api.csproj",
        // Pin the profile: the "https" endpoint is used for VITE_API_BASE_URL below.
        o => o.LaunchProfileName = "https")
    .WaitFor(database)
    .WaitForCompletion(migrations)
    .WithReference(database);

if (seq is not null)
    api.WithReference(seq).WaitFor(seq);

var web = builder.AddViteApp("web", "../WebProject.Web")
    .WithEndpoint("http", e => e.Port = 5173)
    .WithEnvironment("VITE_API_BASE_URL", api.GetEndpoint("https"))
    .WithReference(api);

api.WithReference(web);

builder.Build().Run();
return;

static bool IsSet(string? value) =>
    value is not null && (value == "1" || (bool.TryParse(value, out var b) && b));

static bool IsPortInUse(int port)
{
    try
    {
        using var client = new TcpClient();
        client.Connect("127.0.0.1", port);
        return true;
    }
    catch (SocketException)
    {
        // Connection refused: nothing listens on the port.
        return false;
    }
}
