using System.Text.Json;
using System.Text.Json.Serialization;
using Common.Library.Logging;
using FastEndpoints;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http.Json;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.OpenApi;

namespace Common.Library.Api;

public static class ApiExtensions
{
    extension(WebApplicationBuilder builder)
    {
        /// <summary>
        /// Registers all common API services: Serilog, JSON options, controllers,
        /// FastEndpoints, OpenAPI, ProblemDetails, and CORS.
        /// Call this after <c>builder.AddServiceDefaults()</c>.
        /// </summary>
        public WebApplicationBuilder AddApiDefaults()
        {
            builder.AddSerilogLogging();

            // JSON options for minimal APIs, controllers, and ProblemDetails.
            // FastEndpoints uses its own serializer options, so UseApiDefaults applies the
            // same settings there. Keep the two in step.
            builder.Services.Configure<JsonOptions>(o => ConfigureJson(o.SerializerOptions));

            builder.Services.AddControllers();
            builder.Services.AddFastEndpoints();
            builder.Services.AddOpenApi(o => o.OpenApiVersion = OpenApiSpecVersion.OpenApi3_0);
            builder.Services.AddProblemDetails();
            builder.Services.AddExceptionHandler<GlobalExceptionHandler>();

            // Authentication services — no real scheme registered yet.
            // DevAuthMiddleware (added in UseApiDefaults) satisfies auth locally in Development.
            // Replace with AddAuthentication(...).AddJwtBearer(...) when Entra External ID is configured.
            builder.Services.AddAuthentication();

            // Allowed origins:
            // - Cors:AllowedOrigins: comma-separated list. The Azure workflows and Bicep set it
            //   (Cors__AllowedOrigins) to the Static Web App URL.
            // - the web app URL that Aspire injects locally,
            // - the standalone `npm run dev` URL (port 3000), in Development only.
            HashSet<string> allowedOrigins = [];
            var configuredOrigins = builder.Configuration["Cors:AllowedOrigins"]?
                .Split([',', ';'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries) ?? [];
            foreach (var origin in configuredOrigins)
                allowedOrigins.Add(origin.TrimEnd('/'));
            if (builder.Configuration["services:web:http:0"] is { Length: > 0 } webUrl)
                allowedOrigins.Add(webUrl.TrimEnd('/'));
            if (builder.Environment.IsDevelopment())
                allowedOrigins.Add("http://localhost:3000");

            builder.Services.AddCors(c =>
                c.AddDefaultPolicy(p =>
                {
                    p.SetIsOriginAllowed(allowedOrigins.Contains);
                    p.AllowAnyHeader();
                    p.AllowAnyMethod();
                    p.AllowCredentials();
                }));

            return builder;
        }
    }

    extension(WebApplication app)
    {
        /// <summary>
        /// Configures the common middleware pipeline: OpenAPI (dev), CORS, exception
        /// handling, HTTPS redirection, authorization, controllers, and FastEndpoints.
        /// Call this after <c>app.MapDefaultEndpoints()</c>.
        /// </summary>
        public WebApplication UseApiDefaults()
        {
            // Exception handling goes first, so it catches errors from all later middleware.
            // It uses GlobalExceptionHandler and AddProblemDetails from AddApiDefaults.
            app.UseExceptionHandler();

            if (app.Environment.IsDevelopment())
                app.MapOpenApi();

            app.UseHttpsRedirection();
            app.UseCors();

            app.UseAuthentication();
            // Local development only. Shared environments must use a real identity provider.
            if (app.Environment.IsDevelopment())
                app.UseMiddleware<DevAuthMiddleware>();
            app.UseAuthorization();

            app.MapControllers();

            app.UseFastEndpoints(c =>
            {
                ConfigureJson(c.Serializer.Options);
                c.Endpoints.ShortNames = true;
            });

            return app;
        }
    }

    private static void ConfigureJson(JsonSerializerOptions options)
    {
        options.PropertyNamingPolicy = JsonNamingPolicy.CamelCase;
        options.PropertyNameCaseInsensitive = true;
        options.Converters.Add(new JsonStringEnumConverter());
    }
}
