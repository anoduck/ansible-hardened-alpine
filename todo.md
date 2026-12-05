## Fix Ansible Scraping Rule

There are three small edits, all in `alpine-monitoring.yml`.

**1. The alert rule.** `scrape_samples_scraped` is a gauge, so you can't use `increase()` on it. A rule that catches a target that answers but returns no data would look like this:

```yaml
      - alert: ScrapeReturnsNoSamples
        expr: up == 1 and scrape_samples_scraped == 0
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "{{ $labels.job }} on {{ $labels.instance }} returned no samples"
```

Keep it inside your `{% raw %}` block, since it uses `{{ $labels }}`. If your `for:` is templated from an Ansible variable, leave it outside the raw section the way you already do.

**2. Email resolved notices.** Add one line to the email receiver:

```yaml
      email_configs:
        - to: "{{ alert_email_to }}"
          send_resolved: true
```

**3. The inhibit rule.** Your scrape targets all have different `instance` labels, so `equal: ["instance"]` never matches across jobs. The simpler fix is to delete the inhibit rule and group alerts in the route instead, so all the down alerts arrive in one notification:

```yaml
    route:
      receiver: default
      group_by: ["alertname"]
      group_wait: 30s
      group_interval: 5m
      repeat_interval: 4h
```

If you really want a "critical silences warning" rule, it needs a label the two alerts share, such as `equal: ["job"]`, plus `source_matchers: [severity="critical"]` and `target_matchers: [severity="warning"]`.

Afterwards, run `promtool check rules /etc/prometheus/alert_rules.yml` and `amtool check-config /etc/alertmanager/alertmanager.yml` on the host. Then test by stopping node-exporter: you should get one grouped "firing" email, then a "resolved" email once you start it again.
