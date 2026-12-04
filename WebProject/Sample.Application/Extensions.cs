using Microsoft.Extensions.DependencyInjection;
using Sample.Application.Services;
using Sample.Application.Services.Public;
using Sample.Infrastructure;
using Sample.Public;

namespace Sample.Application;

public static class Extensions
{
    extension(IServiceCollection services)
    {
        public IServiceCollection AddSampleApplication()
        {
            services.AddSampleInfrastructure();

            // Public surface used by other modules (see Sample.Public).
            services.AddScoped<ISampleService, SampleService>();

            // Variant service pattern: two keyed implementations + a resolver proxy.
            // Callers inject ICheckoutService normally; the resolver picks the active
            // variant at request time via IFeatureManager (ExampleFlag flag).
            services.AddKeyedScoped<ICheckoutService, LegacyCheckoutService>(CheckoutVariant.Legacy);
            services.AddKeyedScoped<ICheckoutService, NewCheckoutService>(CheckoutVariant.New);
            services.AddScoped<ICheckoutService, CheckoutServiceResolver>();

            return services;
        }
    }
}