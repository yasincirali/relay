# Relay: API + web istemcisi tek kapta. Web aynı adresten servis edilir (CORS gerekmez, bildirim kökeni aynı).
# Gizli değer imaja girmez; hepsi çalışma anında ortamdan (ConnectionStrings__Relay, Relay__Auth__*, Relay__Push__*, Relay__Apple__*).
# cirruslabs/flutter imajı 3.44.0'da kaldı (3.47.2 etiketi yok, Render derlemesi 2026-12-03 burada kırıldı):
# buildpack-deps git/curl/unzip/xz içerir (apt gerekmez). CI ile aynı sürüm git etiketinden kurulur ki web derlemesi yerel/CI ile birebir olsun.
FROM buildpack-deps:bookworm AS web
RUN git clone --depth 1 --branch 3.47.2 https://github.com/flutter/flutter.git /flutter
# Render derleyicisi tar'ın chown'una izin vermiyor ("Cannot change ownership ... Invalid argument", 2026-12-03).
ENV PATH=/flutter/bin:$PATH TAR_OPTIONS=--no-same-owner
RUN flutter config --no-analytics --enable-web && flutter precache --web
WORKDIR /src/app
COPY app/ ./
RUN flutter pub get && flutter build web --release --no-web-resources-cdn --pwa-strategy=none

FROM mcr.microsoft.com/dotnet/sdk:8.0 AS api
WORKDIR /src
COPY server/ server/
RUN dotnet publish server/Relay.Api -c Release -o /out

FROM mcr.microsoft.com/dotnet/aspnet:8.0
WORKDIR /app
COPY --from=api /out ./
COPY --from=web /src/app/build/web ./wwwroot
COPY db/ /db/
ENV ASPNETCORE_URLS=http://+:8080 Relay__MigrateOnStart=true
EXPOSE 8080
USER app
ENTRYPOINT ["dotnet", "Relay.Api.dll"]
