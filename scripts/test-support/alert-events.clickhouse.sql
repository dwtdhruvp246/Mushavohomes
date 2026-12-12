-- Replace only the FROM logs input with this subquery in a synthetic test.
-- The last 25 rows test split subjects, expired windows, refresh tokens and denials.
SELECT now() - toIntervalSecond(if(i = 31, 602, i % 10)) AS timestamp,
  multiIf(i BETWEEN 8 AND 12, 'auth_logs', i BETWEEN 13 AND 26 OR i >= 38,
    'function_edge_logs', 'edge_logs') AS source,
  map(
    'request.method','POST',
    'request.path',if(i BETWEEN 5 AND 7,'/auth/v1/recover','/auth/v1/token'),
    'request.search',if(i BETWEEN 32 AND 37,'?grant_type=refresh_token','?grant_type=password'),
    'request.headers.cf_connecting_ip',if(i < 8,'192.0.2.1','192.0.2.2'),
    'response.status_code',multiIf(i BETWEEN 5 AND 7,'429',i BETWEEN 13 AND 26,'200',i >= 38,'403','400'),
    'auth_event.action','login','status','200','auth_event.actor_id','test-actor',
    'request.pathname','/functions/v1/private-download',
    'request.sb.auth_user',if(i BETWEEN 23 AND 26,'another-actor','test-actor')
  ) AS log_attributes
FROM (SELECT arrayJoin(range(48)) AS i)
