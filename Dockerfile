# docker build --build-arg SENZING_ACCEPT_EULA=I_ACCEPT_THE_SENZING_EULA -t brian/sz_rabbit_consumer .
# docker run --user $UID -it -v $PWD:/data -e SENZING_ENGINE_CONFIGURATION_JSON brian/sz_rabbit_consumer

ARG BASE_IMAGE=debian:13-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
FROM ${BASE_IMAGE}

LABEL Name="brian/sz_rabbit_consumer" \
      Maintainer="brianmacy@gmail.com" \
      Version="DEV"

USER root

# Senzing runtime from the Senzing apt repository, the way the official
# senzing/senzingsdk-runtime image is built. Installing it means accepting the
# Senzing End User License Agreement
# (https://senzing.com/end-user-license-agreement/): the build stops unless
# SENZING_ACCEPT_EULA=I_ACCEPT_THE_SENZING_EULA. SENZING_VERSION pins the
# package; set it empty for the newest release.
ARG SENZING_ACCEPT_EULA
ARG SENZING_VERSION=4.5.0-26320
ARG SENZING_APT_REPOSITORY_NAME=senzingrepo_2.0.1-1_all.deb
ARG SENZING_APT_REPOSITORY_URL=https://senzing-production-apt.s3.amazonaws.com
RUN if [ "${SENZING_ACCEPT_EULA}" != "I_ACCEPT_THE_SENZING_EULA" ]; then \
        echo "ERROR: pass --build-arg SENZING_ACCEPT_EULA=I_ACCEPT_THE_SENZING_EULA to accept the Senzing EULA" >&2; exit 1; fi \
 && apt-get update \
 && apt-get -y install --no-install-recommends ca-certificates wget \
 && wget -qO "/tmp/${SENZING_APT_REPOSITORY_NAME}" "${SENZING_APT_REPOSITORY_URL}/${SENZING_APT_REPOSITORY_NAME}" \
 && apt-get -y install --no-install-recommends "/tmp/${SENZING_APT_REPOSITORY_NAME}" \
 && rm -f "/tmp/${SENZING_APT_REPOSITORY_NAME}" \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get -y install --no-install-recommends \
      libpq5 "senzingsdk-runtime${SENZING_VERSION:+=${SENZING_VERSION}}" \
 && apt-get -y clean \
 && rm -rf /var/lib/apt/lists/*

ENV LD_LIBRARY_PATH=/opt/senzing/er/lib

# Backend selection (build-time). Default = both on. PostgreSQL only: --build-arg WITH_MSSQL=0.
# MSSQL only: --build-arg WITH_POSTGRES=0. At least one backend is required (the build errors out
# if both are disabled).
#
# The Senzing engine uses per-backend plugins: libpostgresqlplugin.so reaches PostgreSQL via the
# system libpq (libpq5), and libmssqlplugin.so reaches SQL Server via the ODBC driver. So the real
# per-backend dependency is libpq5 (PG) vs the Microsoft ODBC stack (MSSQL) — NOT psycopg2, which
# the consumer never imports (it only uses the SDK + pika). libpq5 is installed with the
# Senzing runtime above; nothing Senzing depends on it, so WITH_POSTGRES=0 purges it for a leaner MSSQL-only image.
ARG WITH_POSTGRES=1
ARG WITH_MSSQL=1

# The senzingsdk-runtime package already ships everything needed to process records: libSz.so,
# all backend plugins (postgresql/mssql/oracle/mysql/sqlite/aurora), and the resources/templates +
# support data under /opt/senzing. So the only build-time additions are python3 + pika + orjson to
# run this script and, for MSSQL, the Microsoft ODBC driver.
#
# Do NOT add senzingsdk-setup here. An earlier version did, to "fix" a SENZ0087 at process time, but
# that was a misdiagnosis: the real cause was a 4.4 engine config run against a 4.3 runtime image,
# whose config referenced feature plugins absent in 4.3. Keep the engine config and SENZING_VERSION
# on the same Senzing version; there are no separate feature-creator .so files to install in v4.
# MSSQL path: msodbcsql18 (ODBC Driver 18) via packages-microsoft-prod.deb (registers the MS apt
# repo + key for Debian 13 / trixie) + an /etc/odbc.ini [MSSQL] DSN with AutoTranslate=No (prevents UTF-8
# corruption; Server/Database/port come from the engine connection string, setupenv.sh). Debian's
# own unixODBC is built WITH --enable-fastvalidate, so we keep it; do NOT substitute Microsoft's
# Ubuntu unixODBC build (~10x slower). The FAQ's 2.3.6-0.1build1 pins are Ubuntu version strings
# and do not exist on the Debian 13 (trixie) base.
# NOTE: use the debian/13 MS repo, not debian/12 — trixie's apt (Sequoia/sqv) rejects the
# older repo key's SHA-1 self-signature ("repository is not signed"); the debian/13 repo
# ships a trixie-compatible key.
RUN apt-get update \
 && apt-get -y install \
      ca-certificates curl gnupg apt-transport-https \
      python3 python3-orjson python3-pika \
 && if [ "$WITH_POSTGRES" != 1 ] && [ "$WITH_MSSQL" != 1 ]; then \
        echo "ERROR: enable at least one of WITH_POSTGRES / WITH_MSSQL" >&2; exit 1; fi \
 && if [ "$WITH_POSTGRES" != 1 ]; then apt-get -y purge libpq5; fi \
 && if [ "$WITH_MSSQL" = 1 ]; then \
        curl -sSL -o /tmp/packages-microsoft-prod.deb https://packages.microsoft.com/config/debian/13/packages-microsoft-prod.deb \
     && dpkg -i /tmp/packages-microsoft-prod.deb \
     && rm -f /tmp/packages-microsoft-prod.deb \
     && apt-get update \
     && ACCEPT_EULA=Y apt-get -y install msodbcsql18 unixodbc \
     && printf '[MSSQL]\nDriver = ODBC Driver 18 for SQL Server\nAutoTranslate = No\n' > /etc/odbc.ini ; fi \
 && apt-get -y autoremove \
 && apt-get -y clean \
 && rm -rf /var/lib/apt/lists/*

COPY sz_rabbit_consumer.py /app/

ENV PYTHONPATH=/opt/senzing/er/sdk/python:/app

USER 1001

WORKDIR /app
ENTRYPOINT ["/app/sz_rabbit_consumer.py"]

