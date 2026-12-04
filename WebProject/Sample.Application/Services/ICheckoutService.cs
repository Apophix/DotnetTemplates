namespace Sample.Application.Services;

public interface ICheckoutService
{
    /// <summary>
    /// Returns the checkout summary. <see cref="CheckoutSummary.Variant"/> tells which
    /// implementation produced it.
    /// </summary>
    Task<CheckoutSummary> GetSummaryAsync(CancellationToken ct = default);
}

public record CheckoutSummary(string Variant, string Description, decimal Total);
