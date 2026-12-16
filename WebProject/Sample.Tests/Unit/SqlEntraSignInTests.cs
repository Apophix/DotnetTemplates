using Microsoft.Data.SqlClient;
using Shouldly;

namespace Sample.Tests.Unit;

public class SqlEntraSignInTests
{
    // Azure SQL takes Microsoft Entra sign-in only. Without Microsoft.Data.SqlClient.Extensions.Azure, the deployed API
    // and the migrations fail at their first connection.
    [Fact]
    public void EntraSignInProvider_IsInstalled() =>
        SqlAuthenticationProvider.GetProvider(SqlAuthenticationMethod.ActiveDirectoryDefault).ShouldNotBeNull();
}
