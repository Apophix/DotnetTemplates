using Azure.Identity;
using Microsoft.Extensions.Configuration.AzureAppConfiguration;
using Microsoft.FeatureManagement;

namespace WebProject.Api;

public static class AppConfigurationExtensions
{
    extension(WebApplicationBuilder builder)
    {
        public WebApplicationBuilder AddAzureAppConfigurationDefaults()
        {
            var endpoint = builder.Configuration["AppConfiguration:Endpoint"];
            if (!string.IsNullOrEmpty(endpoint))
            {
                var credential = new DefaultAzureCredential(new DefaultAzureCredentialOptions
                {
                    ManagedIdentityClientId = builder.Configuration["AZURE_CLIENT_ID"],
                });
                var environment = builder.Environment.EnvironmentName.ToLowerInvariant();
                var slotLabel = builder.Configuration["SLOT_NAME"];

                builder.Configuration.AddAzureAppConfiguration(options =>
                    options.Connect(new Uri(endpoint), credential)
                           .SelectLabels(environment, slotLabel)
                           .ConfigureKeyVault(kv => kv.SetCredential(credential))
                           .ConfigureRefresh(refresh => refresh
                               .Register("Sentinel", refreshAll: true)));

                builder.Services.AddAzureAppConfiguration();
            }

            // Always register so IFeatureManager is available everywhere,
            // including local dev where flags are read from appsettings.
            builder.Services.AddFeatureManagement();

            return builder;
        }
    }

    extension(AzureAppConfigurationOptions options)
    {
        /// <summary>
        /// Loads keys and feature flags: shared (no label), then the environment ("staging", "production"), then the
        /// PR slot ("pr12"), if any. The last one wins, so never select the same label twice: that moves it to the end.
        /// </summary>
        public AzureAppConfigurationOptions SelectLabels(string environment, string? slotLabel)
        {
            string[] labels = string.IsNullOrEmpty(slotLabel)
                ? [LabelFilter.Null, environment]
                : [LabelFilter.Null, environment, slotLabel];

            foreach (var label in labels)
                options.Select(KeyFilter.Any, label);

            // Without its own Select calls, UseFeatureFlags loads only the shared flags, after all the others.
            return options.UseFeatureFlags(flags =>
            {
                foreach (var label in labels)
                    flags.Select(KeyFilter.Any, label);
            });
        }
    }

    extension(WebApplication app)
    {
        public WebApplication UseAzureAppConfigurationDefaults()
        {
            // Only activate the refresh middleware when Azure App Configuration is wired up.
            // IConfigurationRefresherProvider is registered by AddAzureAppConfiguration().
            if (app.Services.GetService<IConfigurationRefresherProvider>() is not null)
                app.UseAzureAppConfiguration();

            return app;
        }
    }
}
