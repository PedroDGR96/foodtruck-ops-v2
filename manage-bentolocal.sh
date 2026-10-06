#!/usr/bin/env bash
# manage-bentolocal.sh — Start/stop/restart the bentolocal-ops Docker compose stack.
# Usage: ./manage-bentolocal.sh [start|stop|restart|status]

set -euo pipefail

COMPOSE_FILE="/home/pedrp/Desktop/bentolocal-ops/compose.yml"
PROJECT="bentolocal-ops"

action=${1:-status}

case "$action" in
  start)
    echo "Starting bentolocal-ops..."
    docker compose -f "$COMPOSE_FILE" up -d
    echo "Waiting for services to become healthy..."
    # Wait for db and redis (the web depends on them)
    for _ in $(seq 1 30); do
      db_healthy=$(docker compose -f "$COMPOSE_FILE" ps db | grep -q "healthy" && echo "yes" || echo "no")
      redis_healthy=$(docker compose -f "$COMPOSE_FILE" ps redis | grep -q "healthy" && echo "yes" || echo "no")
      if [[ "$db_healthy" == "yes" && "$redis_healthy" == "yes" ]]; then
        echo "db and redis are healthy."
        break
      fi
      sleep 2
    done
    # Wait for web to become reachable on port 4002
    for _ in $(seq 1 60); do
      if curl -s -o /dev/null -w "%{http_code}" --max-time 3 http://127.0.0.1:4002/up | grep -q "200"; then
        echo "Web app at http://localhost:4002 is responding 200."
        break
      fi
      sleep 1
    done
    ;;

  stop)
    echo "Stopping bentolocal-ops..."
    docker compose -f "$COMPOSE_FILE" down
    ;;

  restart)
    $0 stop
    sleep 3
    $0 start
    ;;

  status)
    echo "=== Docker compose ps ==="
    docker compose -f "$COMPOSE_FILE" ps
    echo ""
    echo "=== Port checks ==="
    echo -n "Port 4002 (web): "; curl -s -o /dev/null -w "%{http_code}" --max-time 3 http://127.0.0.1:4002/up 2>&1 || echo "not reachable"
    echo -n "Port 5435 (postgres): "; curl -s -o /dev/null -w "%{http_code}" --max-time 3 http://127.0.0.1:5435/up 2>&1 || echo "not reachable"
    echo -n "Port 6382 (redis): "; curl -s -o /dev/null -w "%{http_code}" --max-time 3 http://127.0.0.1:6382/up 2>&1 || echo "not reachable"
    ;;

  *)
    echo "Usage: $0 {start|stop|restart|status}"
    exit 1
    ;;
esac
