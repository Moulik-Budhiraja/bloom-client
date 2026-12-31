#!/bin/zsh
# Builds the web version and puts it on the machine that serves it. Pages that are open offer to reload.
#   ./deploy-web.sh         puts out what's here now
#   ./deploy-web.sh back    goes back to the version before
set -eo pipefail
cd ${0:A:h}
BLOOM_WEB_SSH=${BLOOM_WEB_SSH:-$(git config --local --get bloom.webSSH || true)}
BLOOM_WEB_FOLDER=${BLOOM_WEB_FOLDER:-$(git config --local --get bloom.webFolder || true)}
BLOOM_WEB_JELLYFIN=${BLOOM_WEB_JELLYFIN:-$(git config --local --get bloom.webJellyfin || true)}
BLOOM_WEB_SEERR=${BLOOM_WEB_SEERR-$(git config --local --get bloom.webSeerr || true)}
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
  cp TV/seerr-relay.mjs $stage/
  [[ -z $(git status --porcelain Web Wrapped TV/seerr-relay.mjs) ]] && changes= || changes=' with changes'
  print -r -- "$(git rev-parse --short HEAD)$changes" > $stage/COMMIT
fi

{
  # Everything goes in as text through one connection, because Windows can be on the way.
  cat <<E2
set -eo pipefail
export BLOOM_WEB_JELLYFIN=${(qq)BLOOM_WEB_JELLYFIN}
export BLOOM_WEB_SEERR=${(qq)BLOOM_WEB_SEERR}
mkdir -p -- ${(qq)BLOOM_WEB_FOLDER}
cd -- ${(qq)BLOOM_WEB_FOLDER}
rm -rf new
E2
  if [[ $1 == back ]]; then
    print 'if [ ! -d before/web ]; then echo "There is no version before this one"; exit 1; fi; cp -r before new'
  else
    print 'mkdir new'
    print "base64 -di <<'DATA' | tar -xz -C new"
    COPYFILE_DISABLE=1 tar --no-xattrs -cz -C $stage . | base64 -b 76
    print DATA
  fi
  cat <<'E2'
# now/ and before/ each hold a whole version. web/ is what's served, and also has the files of earlier versions, for pages that are still open.
mkdir -p web/bloom
# Putting the same version out twice leaves the one before it alone. Compressed copies can differ by the time they were made.
if [ -d now ] && ! diff -rq -x COMMIT -x '*.gz' now new > /dev/null; then rm -rf before; mv now before; fi
# They stay for a month after they were last in use.
if [ -d before/web/bloom ]; then (cd before/web/bloom && find . -type f -print0) | (cd web/bloom && xargs -0 touch -c); fi
cp -r new/web/bloom/. web/bloom/
find web/bloom -type f -mtime +30 -delete
# The rules are only read when the server starts. If that fails, the next run knows that it still has to.
if ! cmp -s new/compose.yml compose.yml || ! cmp -s new/bloom.conf.template bloom.conf.template; then touch restart; fi
cp new/compose.yml new/bloom.conf.template .
# Keep the optional TV companion enabled on later deployments too.
if [ "$BLOOM_WEB_SEERR" = off ]; then
  if [ -s seerr-url ] && [ -f new/seerr-relay.mjs ]; then docker compose --profile requests stop requests < /dev/null; fi
  rm -f seerr-url
elif [ -n "$BLOOM_WEB_SEERR" ]; then
  printf '%s\n' "$BLOOM_WEB_SEERR" > seerr-url
fi
if [ -f new/seerr-relay.mjs ] && [ -s seerr-url ]; then
  if ! cmp -s new/seerr-relay.mjs seerr-relay.mjs; then touch restart; fi
  cp new/seerr-relay.mjs .
  export BLOOM_WEB_SEERR="$(cat seerr-url)" COMPOSE_PROFILES=requests REQUESTS=on
fi
cp new/web/index.html.gz web/
cp new/web/index.html web/index.new
mv web/index.new web/index.html
rm -rf now
mv new now
docker compose up -d $([ ! -f restart ] || echo --force-recreate) < /dev/null 2>&1 | tail -1
rm -f restart
there=http://127.0.0.1:37690
for i in 1 2 3 4 5 6 7 8 9 10; do
  if curl -fs -H 'Accept: text/html' $there/ | cmp -s - web/index.html && curl -fs -o /dev/null $there$(grep -o '/bloom/bloom-[^"]*\.js' web/index.html); then
    if [ "${REQUESTS:-off}" != on ] || [ "$(curl -s -o /dev/null -w '%{http_code}' $there/bloom/seerr/search)" = 401 ]; then echo "Bloom $(cat now/COMMIT) is up"; exit; fi
  fi
  sleep 1
done
echo "The page doesn't come up"
docker logs --tail 20 bloom-web
exit 1
E2
} | $there bash
