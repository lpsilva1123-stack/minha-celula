-- MINHA CÉLULA — PARTE 4 (teste grátis de 7 dias + assinatura pela Kiwify)
-- Pode rodar de novo sem problema.

alter table igrejas add column if not exists plano_ate timestamptz not null default (now() + interval '7 days');

-- Assinaturas recebidas da Kiwify, pelo e-mail de quem pagou.
-- Se a igreja pagar antes de criar a conta, o acesso é aplicado quando ela criar.
create table if not exists assinaturas_kiwify (
  email            text primary key,
  subscription_id  text,
  status           text,
  acesso_ate       timestamptz,
  ultimo_evento    text,
  atualizado_em    timestamptz not null default now()
);

-- Registro de tudo que a Kiwify enviou (para conferir se algo der errado).
create table if not exists kiwify_eventos (
  id           bigserial primary key,
  recebido_em  timestamptz not null default now(),
  evento       text,
  email        text,
  payload      jsonb
);

alter table assinaturas_kiwify enable row level security;
alter table kiwify_eventos     enable row level security;

-- Painel da igreja: bloqueia quando o teste ou a assinatura venceu.
create or replace function _igreja_admin() returns igrejas
language plpgsql stable security definer set search_path = public as $$
declare r igrejas;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  select * into r from igrejas where owner = auth.uid();
  if r.id is null then raise exception 'SEM_IGREJA'; end if;
  if r.plano_ate < now() then raise exception 'ASSINATURA_VENCIDA'; end if;
  return r;
end $$;

-- Link do líder: também para de funcionar enquanto a igreja estiver sem assinatura.
create or replace function _celula_token(p_token text) returns celulas
language plpgsql stable security definer set search_path = public as $$
declare c celulas;
begin
  select c2.* into c
    from celula_links l join celulas c2 on c2.id = l.celula_id
   where l.token = p_token and not l.revogado and now() < l.expira_em and c2.ativa
   limit 1;
  if c.id is null then raise exception 'LINK_INVALIDO'; end if;
  if (select plano_ate from igrejas where id = c.igreja_id) < now() then raise exception 'IGREJA_INATIVA'; end if;
  return c;
end $$;

create or replace function admin_status() returns json
language plpgsql stable security definer set search_path = public as $$
declare r igrejas; v_email text;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  select lower(email) into v_email from auth.users where id = auth.uid();
  select * into r from igrejas where owner = auth.uid();
  return json_build_object(
    'email', v_email,
    'igreja', case when r.id is null then null else row_to_json(r) end,
    'assinatura', (select row_to_json(a) from (
        select status, acesso_ate, ultimo_evento from assinaturas_kiwify where email = v_email) a)
  );
end $$;

create or replace function admin_criar_igreja(p_nome text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare r igrejas; v_email text; v_pago timestamptz;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  if coalesce(trim(p_nome), '') = '' then raise exception 'NOME_OBRIGATORIO'; end if;
  select lower(email) into v_email from auth.users where id = auth.uid();
  select acesso_ate into v_pago from assinaturas_kiwify where email = v_email;
  insert into igrejas (owner, nome, plano_ate)
  values (auth.uid(), trim(p_nome), greatest(now() + interval '7 days', coalesce(v_pago, now())))
  on conflict (owner) do update set nome = excluded.nome
  returning * into r;
  return row_to_json(r);
end $$;

-- Chamada só pelo servidor (função kiwify-webhook), nunca pelo navegador.
create or replace function kiwify_aplicar(p_evento text, p_email text, p_subscription_id text,
  p_status text, p_acesso_ate timestamptz, p_payload jsonb) returns json
language plpgsql volatile security definer set search_path = public as $$
declare v_email text := lower(trim(coalesce(p_email, ''))); v_ate timestamptz; n int;
begin
  insert into kiwify_eventos (evento, email, payload) values (p_evento, v_email, p_payload);
  if v_email = '' then return json_build_object('ok', false, 'motivo', 'sem_email'); end if;

  if p_evento in ('order_approved', 'subscription_renewed') then
    v_ate := coalesce(p_acesso_ate, now() + interval '31 days');
  elsif p_evento = 'subscription_canceled' then
    v_ate := coalesce(p_acesso_ate, now());          -- usa até o fim do período já pago
  elsif p_evento in ('order_refunded', 'chargeback') then
    v_ate := now();
  else
    return json_build_object('ok', true, 'ignorado', p_evento);
  end if;

  insert into assinaturas_kiwify (email, subscription_id, status, acesso_ate, ultimo_evento, atualizado_em)
  values (v_email, p_subscription_id, p_status, v_ate, p_evento, now())
  on conflict (email) do update set
    subscription_id = coalesce(excluded.subscription_id, assinaturas_kiwify.subscription_id),
    status = excluded.status, acesso_ate = excluded.acesso_ate,
    ultimo_evento = excluded.ultimo_evento, atualizado_em = now();

  update igrejas i set plano_ate = v_ate
    from auth.users u where u.id = i.owner and lower(u.email) = v_email;
  get diagnostics n = row_count;
  return json_build_object('ok', true, 'evento', p_evento, 'igreja_atualizada', n > 0, 'acesso_ate', v_ate);
end $$;

revoke all on function _igreja_admin()     from public, anon, authenticated;
revoke all on function _celula_token(text) from public, anon, authenticated;
revoke all on function admin_status(), admin_criar_igreja(text) from public, anon;
grant execute on function admin_status(), admin_criar_igreja(text) to authenticated;
revoke all on function kiwify_aplicar(text,text,text,text,timestamptz,jsonb) from public, anon, authenticated;
grant execute on function kiwify_aplicar(text,text,text,text,timestamptz,jsonb) to service_role;

-- Token do webhook da Kiwify guardado no Vault (segredo "kiwify_token"), lido só pelo servidor.
-- Para gravar o token: select vault.create_secret('SEU_TOKEN', 'kiwify_token');
create or replace function kiwify_token() returns text
language sql stable security definer set search_path = public, vault as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'kiwify_token' limit 1;
$$;
revoke all on function kiwify_token() from public, anon, authenticated;
grant execute on function kiwify_token() to service_role;
