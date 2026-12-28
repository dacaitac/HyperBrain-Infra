#!/bin/sh
# Dead man's switch (ADR-021 F8'): every 5 minutes push HyperBrain/Heartbeat to
# CloudWatch. 1 = Grafana and Prometheus answer, 0 = they do not. No datapoint at
# all means this host is gone; the CloudWatch alarm covers both cases.
set -eu
: "${AWS_ACCESS_KEY_ID:?}" "${AWS_SECRET_ACCESS_KEY:?}" "${AWS_REGION:=us-east-1}"

value=0
if curl -sf -m 10 http://100.110.72.116:3000/api/health >/dev/null &&
   curl -sf -m 10 http://127.0.0.1:9090/-/healthy >/dev/null; then
  value=1
fi

# Credentials go through stdin so they never show up in the process list.
printf 'user = "%s:%s"\n' "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" |
  curl -sf -m 20 -K - --aws-sigv4 "aws:amz:${AWS_REGION}:monitoring" \
    "https://monitoring.${AWS_REGION}.amazonaws.com/" \
    --data "Action=PutMetricData&Version=2010-08-01&Namespace=HyperBrain" \
    --data "MetricData.member.1.MetricName=Heartbeat&MetricData.member.1.Value=${value}" >/dev/null
