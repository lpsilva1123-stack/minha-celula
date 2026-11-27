-- MINHA CÉLULA — PARTE 1 de 3 (tabelas e funções internas). Rode esta primeiro.
-- ---------- TABELAS ----------
create table if not exists igrejas (
  id         uuid primary key default gen_random_uuid(),
  owner      uuid not null unique references auth.users(id) on delete cascade,
  nome       text not null,
  fuso       text not null default 'America/Sao_Paulo',
  criado_em  timestamptz not null default now()
);

create table if not exists celulas (
  id              uuid primary key default gen_random_uuid(),
  igreja_id       uuid not null references igrejas(id) on delete cascade,
  nome            text not null,
  lider_nome      text not null default '',
  lider_telefone  text not null default '',
  dia_semana      text not null default '',
  horario         text not null default '',
  endereco        text not null default '',
  ativa           boolean not null default true,
  criado_em       timestamptz not null default now()
);

create table if not exists celula_links (
  id         uuid primary key default gen_random_uuid(),
  celula_id  uuid not null references celulas(id) on delete cascade,
  token      text not null unique,
  mes        date not null,
  expira_em  timestamptz not null,
  revogado   boolean not null default false,
  criado_em  timestamptz not null default now()
);

create table if not exists membros (
  id          uuid primary key default gen_random_uuid(),
  celula_id   uuid not null references celulas(id) on delete cascade,
  nome        text not null,
  telefone    text not null default '',
  aniversario date,
  funcao      text not null default 'Membro',
  ativo       boolean not null default true,
  criado_em   timestamptz not null default now()
);

create table if not exists visitantes (
  id               uuid primary key default gen_random_uuid(),
  celula_id        uuid not null references celulas(id) on delete cascade,
  nome             text not null,
  telefone         text not null default '',
  visitas          int  not null default 0,
  primeira_visita  date,
  ultima_visita    date,
  convertido       boolean not null default false,
  criado_em        timestamptz not null default now()
);

create table if not exists reunioes (
  id           uuid primary key default gen_random_uuid(),
  celula_id    uuid not null references celulas(id) on delete cascade,
  data         date not null,
  oferta       numeric(12,2) not null default 0,
  observacoes  text not null default '',
  travada      boolean not null default true,
  enviado_em   timestamptz not null default now(),
  unique (celula_id, data)
);

create table if not exists presencas (
  reuniao_id  uuid not null references reunioes(id) on delete cascade,
  membro_id   uuid not null references membros(id) on delete cascade,
  presente    boolean not null,
  primary key (reuniao_id, membro_id)
);

create table if not exists visitas (
  reuniao_id    uuid not null references reunioes(id) on delete cascade,
  visitante_id  uuid not null references visitantes(id) on delete cascade,
  primary key (reuniao_id, visitante_id)
);

create index if not exists idx_celulas_igreja   on celulas(igreja_id);
create index if not exists idx_links_celula     on celula_links(celula_id, mes);
create index if not exists idx_membros_celula   on membros(celula_id);
create index if not exists idx_visit_celula     on visitantes(celula_id);
create index if not exists idx_reunioes_celula  on reunioes(celula_id, data);

-- Segurança: ninguém lê as tabelas direto. Tudo passa pelas funções abaixo.
alter table igrejas      enable row level security;
alter table celulas      enable row level security;
alter table celula_links enable row level security;
alter table membros      enable row level security;
alter table visitantes   enable row level security;
alter table reunioes     enable row level security;
alter table presencas    enable row level security;
alter table visitas      enable row level security;

-- ---------- FUNÇÕES INTERNAS ----------
create or replace function _igreja_admin() returns igrejas
language plpgsql stable security definer set search_path = public as $$
declare r igrejas;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  select * into r from igrejas where owner = auth.uid();
  if r.id is null then raise exception 'SEM_IGREJA'; end if;
  return r;
end $$;

create or replace function _celula_token(p_token text) returns celulas
language plpgsql stable security definer set search_path = public as $$
declare c celulas;
begin
  select c2.* into c
    from celula_links l join celulas c2 on c2.id = l.celula_id
   where l.token = p_token and not l.revogado and now() < l.expira_em and c2.ativa
   limit 1;
  if c.id is null then raise exception 'LINK_INVALIDO'; end if;
  return c;
end $$;

create or replace function _hoje(p_igreja uuid) returns date
language sql stable security definer set search_path = public as $$
  select (now() at time zone fuso)::date from igrejas where id = p_igreja;
$$;

-- Gera o link do mês atual para cada célula ativa que ainda não tem.
-- O link vale até o dia 3 do mês seguinte (folga para quem envia atrasado).
create or replace function _gerar_links(p_igreja uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
declare v_fuso text; v_mes date; v_exp timestamptz;
begin
  select fuso into v_fuso from igrejas where id = p_igreja;
  v_mes := date_trunc('month', (now() at time zone v_fuso)::date)::date;
  v_exp := ((v_mes + interval '1 month' + interval '3 days')::timestamp) at time zone v_fuso;
  insert into celula_links (celula_id, token, mes, expira_em)
  select c.id, replace(gen_random_uuid()::text, '-', ''), v_mes, v_exp
    from celulas c
   where c.igreja_id = p_igreja and c.ativa
     and not exists (select 1 from celula_links l
                      where l.celula_id = c.id and l.mes = v_mes and not l.revogado);
end $$;

