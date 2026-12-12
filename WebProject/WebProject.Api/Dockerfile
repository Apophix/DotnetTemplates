FROM mcr.microsoft.com/dotnet/sdk:11.0 AS build
WORKDIR /src
COPY . .
# The build runs config/gen-config.cs, which writes every app's config. The web app is not in this image.
RUN mkdir -p WebProject.Web
RUN dotnet restore WebProject.Api/WebProject.Api.csproj
RUN dotnet publish WebProject.Api/WebProject.Api.csproj \
    --configuration Release \
    --no-restore \
    --output /app/publish \
 && rm -f /app/publish/appsettings.Development.json

FROM mcr.microsoft.com/dotnet/aspnet:11.0
WORKDIR /app
COPY --from=build /app/publish .
EXPOSE 8080
USER app
ENTRYPOINT ["dotnet", "WebProject.Api.dll"]
