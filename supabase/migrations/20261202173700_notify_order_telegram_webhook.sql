begin;

drop trigger if exists notify_order_telegram_webhook on public.orders;

create trigger notify_order_telegram_webhook
after insert on public.orders
for each row
execute function supabase_functions.http_request(
  'https://eiaznpbbmsesvwwfoeur.supabase.co/functions/v1/notify-order',
  'POST',
  '{"Content-Type":"application/json"}',
  '{}',
  '5000'
);

commit;
