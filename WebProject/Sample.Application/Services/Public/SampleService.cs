using Microsoft.EntityFrameworkCore;
using Sample.Application.Mapping;
using Sample.Infrastructure.Persistence;
using Sample.Public;
using Sample.Public.Objects;

namespace Sample.Application.Services.Public;

public class SampleService(SampleDbContext db) : ISampleService
{
    public async Task<SampleItemDto?> GetSampleItemAsync(Guid id, CancellationToken cancellationToken = default)
    {
        var item = await db.SampleItems
            .AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id, cancellationToken);

        // modules communicate via dedicated DTOs, so we convert the domain entity to a DTO before returning it.
        return item?.ToDto();
    }
}
