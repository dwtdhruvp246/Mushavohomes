-- Run against the project's unified Supabase logs with the last 24 hours available.
-- Keep the grouping key inside the engine. A response does not prove a local save.
SELECT signal, max(hits) AS peak, formatDateTime(max(at_time),'%Y-%m-%dT%H:%i:%SZ','UTC') AS observed_utc,
  substring(lower(hex(SHA256(concat(signal,subject_key,toString(min(at_time)))))),1,12) AS case_ref
FROM (
  SELECT at_time, signal, subject_key, count() OVER (
    PARTITION BY signal, subject_key ORDER BY toUnixTimestamp(at_time)
    RANGE BETWEEN 599 PRECEDING AND CURRENT ROW
  ) AS hits
  FROM (
    SELECT timestamp AS at_time,
      multiIf(
        source = 'edge_logs' AND log_attributes['request.method'] = 'POST'
          AND log_attributes['request.path'] = '/auth/v1/token'
          AND position(log_attributes['request.search'], 'grant_type=password') > 0
          AND log_attributes['response.status_code'] IN ('400','401','403','429'), 'password_rejected',
        source = 'edge_logs' AND log_attributes['request.method'] = 'POST'
          AND log_attributes['request.path'] = '/auth/v1/recover'
          AND log_attributes['response.status_code'] = '429', 'recovery_throttled',
        source = 'auth_logs' AND log_attributes['auth_event.action'] = 'login'
          AND log_attributes['status'] = '200', 'login_burst',
        source = 'function_edge_logs' AND log_attributes['request.method'] = 'POST'
          AND log_attributes['request.pathname'] = '/functions/v1/private-download'
          AND log_attributes['response.status_code'] = '200', 'private_file_burst',
        '') AS signal,
      multiIf(source = 'edge_logs', log_attributes['request.headers.cf_connecting_ip'],
        source = 'auth_logs', log_attributes['auth_event.actor_id'],
        log_attributes['request.sb.auth_user']) AS subject_key
    FROM logs
    WHERE source IN ('edge_logs','auth_logs','function_edge_logs')
      AND timestamp >= now() - INTERVAL 80 MINUTE AND timestamp <= now()
  ) AS events WHERE signal != '' AND notEmpty(subject_key)
) AS measured
WHERE at_time >= now() - INTERVAL 70 MINUTE
  AND hits >= multiIf(signal = 'private_file_burst', 10, signal = 'recovery_throttled', 3, 5)
GROUP BY signal, subject_key
ORDER BY observed_utc DESC LIMIT 100
