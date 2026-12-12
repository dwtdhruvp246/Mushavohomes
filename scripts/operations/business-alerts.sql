-- Run as a trusted database operator. No changes, raw audit rows or payment details.
WITH signals AS (
  SELECT a.id, a.created_at AS observed,
    CASE WHEN a.target_table = 'profiles' THEN 'profile_access_change'
         ELSE 'permission_change' END AS signal
  FROM public.audit_logs a
  WHERE a.created_at >= now() - interval '70 minutes' AND a.created_at <= now()
    AND (
      (a.target_table = 'profiles' AND a.action = 'insert' AND EXISTS (
        SELECT 1 FROM public.profiles p WHERE p.id = a.target_id AND p.role IN ('super_admin','admin_staff')))
      OR (a.target_table = 'profiles' AND a.action IN ('update','archive','approve')
       AND (a.details->'changed_fields') ?| array['role','access_suspended_at','archived_at','staff_subscription_status'])
      OR (a.target_table IN ('staff_permissions','admin_staff_country_assignments',
                 'management_staff_permissions','management_landlord_permissions')
          AND a.action IN ('insert','update','delete','archive','approve'))
    )
  UNION ALL
  SELECT r.id, r.due_on::timestamp AT TIME ZONE 'UTC' AS observed,
    CASE WHEN r.currency IS DISTINCT FROM p.currency OR r.amount > p.amount
         THEN 'refund_mismatch' ELSE 'refund_overdue' END
  FROM mushavo_private.billing_refunds r
  JOIN mushavo_private.billing_payments p ON r.payment_id = p.id
  WHERE r.currency IS DISTINCT FROM p.currency OR r.amount > p.amount
     OR (r.returned_at IS NULL AND r.due_on < (now() AT TIME ZONE 'UTC')::date)
)
SELECT signal, CASE WHEN signal LIKE 'refund_%' THEN 'due_date' ELSE 'event_time' END AS time_kind,
       to_char(observed AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"') AS observed_utc,
       left(encode(sha256(convert_to(signal || id::text,'UTF8')),'hex'),12) AS case_ref
FROM signals
ORDER BY (signal = 'refund_mismatch') DESC, observed DESC, case_ref LIMIT 100;
