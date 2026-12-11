#!/usr/bin/env bash

set -u
set -o pipefail

sed -i "s|^URL=.*|URL=\"${SHUFFLE_URL//&/\\&}\"|" /soar.sh

echo "Waiting for database to be ready ..."
while true; do
    pg_isready -U $POSTGRES_CONCERTO_USER -h postgres
    if [ $? -eq 0 ]; then
        break
    else
        sleep 2
    fi
done
echo "Database is ready"

echo "Waiting for elasticsearch to be ready ..."
until curl --silent --fail --user elastic:$ELASTIC_PASSWORD 'http://es01:9200/_cluster/health?wait_for_status=yellow&timeout=30s'; do
    sleep 2
done
echo "Elasticsearch is ready"

echo "Waiting for 'alerts' index to be present ..."
until curl --fail --output /dev/null --silent --head --user elastic:$ELASTIC_PASSWORD 'http://es01:9200/alerts'; do
    sleep 2
done
echo "'alerts' index is ready"

echo "Running GUI"
sleep 20
/usr/local/bin/prewikka-cli -C 'sync plugin'

PLAINTEXT_PASSWORD="$GUI_PASSWORD"
HASHED_PASSWORD=$(python3 -c "import passlib.hash; print(passlib.hash.sha256_crypt.hash('$PLAINTEXT_PASSWORD'))")

PGPASSWORD=$POSTGRES_CONCERTO_USER psql -d $POSTGRES_CONCERTO_DB -h postgres -U $POSTGRES_CONCERTO_USER -c "UPDATE prewikka_user_configuration SET config = '{\"\": {\"password\": \"$HASHED_PASSWORD\"}}' WHERE userid = '21232f297a57a5a743894a0e4a801fc3';" || :
echo "Webinterface's admin's password sets to $PLAINTEXT_PASSWORD"

/usr/local/bin/prewikka-httpd -p 80
