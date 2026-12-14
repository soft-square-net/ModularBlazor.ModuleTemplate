using Microsoft.EntityFrameworkCore;
using soft.square.net.WebApi.Data;
using ModularBlazor.Module.ERP.ModuleName.Core.NoteAggregate;
using ModularBlazor.Module.ERP.ModuleName.Core.NoteAggregate.Specifications;

namespace ModularBlazor.Module.ERP.ModuleName.IntegrationTests.Data;

public sealed class PostgreSqlTests(PostgreSqlDatabase database) : IClassFixture<PostgreSqlDatabase>
{
    private static readonly DateTimeOffset Now = new(2026, 11, 20, 9, 0, 0, TimeSpan.Zero);
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task TheMigrationsBuildTheDatabaseTheModelDescribes()
    {
        await using var context = database.For("acme");

        (await context.Database.GetPendingMigrationsAsync(Ct)).ShouldBeEmpty();
        context.Database.HasPendingModelChanges().ShouldBeFalse();
    }

    [Fact]
    public async Task AStaleEditIsRefused()
    {
        int id;
        await using (var context = database.For("acme"))
            id = (await new EfRepository<Note>(context).AddAsync(Note.Create("user-1", "Title", null, Now), Ct)).Id;

        await using var first = database.For("acme");
        await using var second = database.For("acme");
        var mine = await new EfRepository<Note>(first).FirstOrDefaultAsync(new NoteByIdSpec(id), Ct);
        var theirs = await new EfRepository<Note>(second).FirstOrDefaultAsync(new NoteByIdSpec(id), Ct);

        mine!.Edit("Mine", null, Now);
        await new EfRepository<Note>(first).UpdateAsync(mine, Ct);

        theirs!.Edit("Theirs", null, Now);
        await Should.ThrowAsync<DbUpdateConcurrencyException>(() => new EfRepository<Note>(second).UpdateAsync(theirs, Ct));
    }
}
