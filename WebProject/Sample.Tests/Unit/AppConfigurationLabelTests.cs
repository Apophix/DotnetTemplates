using System.Net;
using System.Text;
using System.Text.Json;
using System.Web;
using Azure.Core.Pipeline;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Configuration.AzureAppConfiguration;
using WebProject.Api;

namespace Sample.Tests.Unit;

public class AppConfigurationLabelTests
{
    // The store holds the key "Plain" and the flag "Flag" for each label. The value names the label that won.
    [Theory]
    [InlineData(new[] { "" }, null, "shared")]
    [InlineData(new[] { "", "production" }, null, "production")]
    [InlineData(new[] { "", "production", "pr1" }, null, "production")]
    [InlineData(new[] { "", "production", "pr1" }, "pr1", "pr1")]
    [InlineData(new[] { "", "production" }, "pr1", "production")]
    public void MostSpecificLabel_Wins(string[] labelsInStore, string? slot, string expected)
    {
        var configuration = new ConfigurationBuilder()
            .AddAzureAppConfiguration(options => options
                .Connect("Endpoint=https://fake.azconfig.io;Id=id;Secret=c2VjcmV0")
                .ConfigureClientOptions(client =>
                {
                    client.Transport = new HttpClientTransport(new FakeStore(labelsInStore));
                    client.Retry.MaxRetries = 0;
                })
                .SelectLabels("production", slot))
            .Build();

        configuration["Plain"].ShouldBe(expected);
        configuration.AsEnumerable()
            .Where(setting => setting.Key.EndsWith(":winner", StringComparison.Ordinal))
            .Select(setting => setting.Value)
            .ShouldBe([expected]);
    }

    private sealed class FakeStore(string[] labels) : HttpMessageHandler
    {
        protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var query = HttpUtility.ParseQueryString(request.RequestUri!.Query);
            var label = (query["label"] ?? "").Trim('\0');
            var winner = label == "" ? "shared" : label;

            var items = new List<object>();
            if (labels.Contains(label))
            {
                items.Add(Setting(".appconfig.featureflag/Flag", "application/vnd.microsoft.appconfig.ff+json;charset=utf-8",
                    JsonSerializer.Serialize(new
                    {
                        id = "Flag",
                        enabled = true,
                        conditions = new { client_filters = new[] { new { name = "F", parameters = new { winner } } } },
                    })));
                if (!(query["key"] ?? "").StartsWith(".appconfig.featureflag", StringComparison.Ordinal))
                    items.Add(Setting("Plain", "", winner));
            }

            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                RequestMessage = request,
                Content = new StringContent(JsonSerializer.Serialize(new { items }), Encoding.UTF8,
                    "application/vnd.microsoft.appconfig.kvset+json"),
            };

            object Setting(string key, string contentType, string value) => new
            {
                etag = $"{key}-{winner}",
                key,
                label = label == "" ? null : label,
                content_type = contentType,
                value,
                last_modified = "2026-01-01T00:00:00Z",
                locked = false,
                tags = new { },
            };
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(Send(request, cancellationToken));
    }
}
