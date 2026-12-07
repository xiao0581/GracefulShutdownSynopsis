FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src
COPY OrderWorker/OrderWorker.csproj OrderWorker/
COPY Shared/ Shared/
RUN dotnet restore OrderWorker/OrderWorker.csproj
COPY OrderWorker/ OrderWorker/
RUN dotnet publish OrderWorker/OrderWorker.csproj -c Release -o /app --no-restore

FROM mcr.microsoft.com/dotnet/aspnet:8.0
WORKDIR /app
COPY --from=build /app .
USER $APP_UID
ENTRYPOINT ["dotnet", "OrderWorker.dll"]
