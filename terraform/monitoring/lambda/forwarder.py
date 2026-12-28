"""Forward CloudWatch alarm notifications (via SNS) to an ntfy.sh topic."""
import json
import os
import urllib.request


def message_for(record):
    alarm = json.loads(record["Sns"]["Message"])
    firing = alarm["NewStateValue"] == "ALARM"
    title = f'{"ALERT" if firing else "Recovered"}: {alarm["AlarmName"]}'
    body = alarm.get("AlarmDescription") or alarm["AlarmName"]
    return title, body, "high" if firing else "default"


def handler(event, _context):
    for record in event["Records"]:
        title, body, priority = message_for(record)
        request = urllib.request.Request(
            f'https://ntfy.sh/{os.environ["NTFY_TOPIC"]}',
            data=body.encode(),
            headers={"Title": title, "Priority": priority},
            method="POST",
        )
        with urllib.request.urlopen(request, timeout=10):
            pass
