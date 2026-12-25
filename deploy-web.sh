#!/bin/zsh
# Builds the web version and puts it on the machine that serves it. Pages that are open offer to reload.
#   ./deploy-web.sh         puts out what's here now
#   ./deploy-web.sh back    goes back to the version before
set -eo pipefail
cd ${0:A:h}
BLOOM_WEB_SSH=${BLOOM_WEB_SSH:-$(git config --local --get bloom.webSSH || true)}
BLOOM_WEB_FOLDER=${BLOOM_WEB_FOLDER:-$(git config --local --get bloom.webFolder || true)}
BLOOM_WEB_JELLYFIN=${BLOOM_WEB_JELLYFIN:-$(git config --local --get bloom.webJellyfin || true)}
: ${BLOOM_WEB_SSH:?Set BLOOM_WEB_SSH to the SSH command for the web server}
: ${BLOOM_WEB_FOLDER:?Set BLOOM_WEB_FOLDER to the deployment directory on the web server}
: ${BLOOM_WEB_JELLYFIN:?Set BLOOM_WEB_JELLYFIN to the Jellyfin URL reachable from the web server}
there=(${=BLOOM_WEB_SSH})
stage=$(mktemp -d)
trap 'rm -rf $stage' EXIT

if [[ $1 != back ]]; then
  ./build-web.sh
  rsync -a build/web $stage/
  cp Web/server/{compose.yml,bloom.conf.template} $stage/
  [[ -z $(git status --porcelain Web) ]] && changes= || changes=' with changes'
  print -r -- "$(git rev-parse --short HEAD)$changes" > $stage/COMMIT
fi

{
  # Everything goes in as text through one connection, because Windows can be on the way.
  cat <<E2
set -e
export BLOOM_WEB_JELLYFIN=${(qq)BLOOM_WEB_JELLYFIN}
mkdir -p -- ${(qq)BLOOM_WEB_FOLDER}
cd -- ${(qq)BLOOM_WEB_FOLDER}
rm -rf new
mkdir new
E2
  if [[ $1 == back ]]; then
    print 'mkdir new/web; cp before/index.html* new/web/; cp before/COMMIT compose.yml bloom.conf.template new/'
  else
    print "base64 -di <<'DATA' | tar -xz -C new"
    COPYFILE_DISABLE=1 tar --no-xattrs -cz -C $stage . | base64 -b 76
    print DATA
  fi
  cat <<'E2'
mkdir -p web/bloom before
if [ -f web/index.html ]; then cp web/index.html web/index.html.gz COMMIT before/; fi
# Files of the last versions stay for a month, for pages that are still open.
if [ -d new/web/bloom ]; then cp -r new/web/bloom/. web/bloom/; find web/bloom -type f -mtime +30 -delete; fi
again=
if ! cmp -s new/compose.yml compose.yml || ! cmp -s new/bloom.conf.template bloom.conf.template; then again=--force-recreate; fi
cp new/compose.yml new/bloom.conf.template new/COMMIT .
cp new/web/index.html.gz web/
mv new/web/index.html web/
rm -rf new
docker compose up -d $again < /dev/null 2>&1 | tail -1
for i in 1 2 3 4 5 6 7 8 9 10; do
  if curl -fs -H 'Accept: text/html' http://127.0.0.1:37690/ | cmp -s - web/index.html; then echo "Bloom $(cat COMMIT) is up"; exit; fi
  sleep 1
done
echo "The page doesn't come up"
docker logs --tail 20 bloom-web
exit 1
E2
} | $there bash
