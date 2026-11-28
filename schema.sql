-- =====================================================================
--  MINHA CÉLULA — banco de dados (Supabase / PostgreSQL)
--  Cole tudo no Supabase > SQL Editor > New query > Run.
--  Pode rodar de novo sem problema (usa "if not exists" / "or replace").
-- =====================================================================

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

-- Gera o link fixo de cada célula ativa que ainda não tem um.
-- O link não vence: só deixa de funcionar com "Trocar link" ou ao desativar a célula.
create or replace function _gerar_links(p_igreja uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  insert into celula_links (celula_id, token, mes, expira_em)
  select c.id, replace(gen_random_uuid()::text, '-', ''), current_date, 'infinity'::timestamptz
    from celulas c
   where c.igreja_id = p_igreja and c.ativa
     and not exists (select 1 from celula_links l where l.celula_id = c.id and not l.revogado);
end $$;

update celula_links set expira_em = 'infinity' where not revogado;

-- ---------- IGREJA (precisa estar logado) ----------
create or replace function admin_status() returns json
language plpgsql stable security definer set search_path = public as $$
declare r igrejas;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  select * into r from igrejas where owner = auth.uid();
  return json_build_object('igreja', case when r.id is null then null else row_to_json(r) end);
end $$;

create or replace function admin_criar_igreja(p_nome text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare r igrejas;
begin
  if auth.uid() is null then raise exception 'NAO_AUTENTICADO'; end if;
  if coalesce(trim(p_nome), '') = '' then raise exception 'NOME_OBRIGATORIO'; end if;
  insert into igrejas (owner, nome) values (auth.uid(), trim(p_nome))
  on conflict (owner) do update set nome = excluded.nome
  returning * into r;
  return row_to_json(r);
end $$;

create or replace function admin_salvar_celula(
  p_id uuid, p_nome text, p_lider_nome text, p_lider_telefone text,
  p_dia_semana text, p_horario text, p_endereco text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare ig igrejas; c celulas;
begin
  ig := _igreja_admin();
  if coalesce(trim(p_nome), '') = '' then raise exception 'NOME_OBRIGATORIO'; end if;
  if p_id is null then
    insert into celulas (igreja_id, nome, lider_nome, lider_telefone, dia_semana, horario, endereco)
    values (ig.id, trim(p_nome), coalesce(p_lider_nome,''), coalesce(p_lider_telefone,''),
            coalesce(p_dia_semana,''), coalesce(p_horario,''), coalesce(p_endereco,''))
    returning * into c;
  else
    update celulas set nome = trim(p_nome), lider_nome = coalesce(p_lider_nome,''),
           lider_telefone = coalesce(p_lider_telefone,''), dia_semana = coalesce(p_dia_semana,''),
           horario = coalesce(p_horario,''), endereco = coalesce(p_endereco,'')
     where id = p_id and igreja_id = ig.id
    returning * into c;
    if c.id is null then raise exception 'NAO_ENCONTRADO'; end if;
  end if;
  perform _gerar_links(ig.id);
  return row_to_json(c);
end $$;

create or replace function admin_desativar_celula(p_id uuid) returns json
language plpgsql volatile security definer set search_path = public as $$
declare ig igrejas;
begin
  ig := _igreja_admin();
  update celulas set ativa = false where id = p_id and igreja_id = ig.id;
  update celula_links set revogado = true where celula_id = p_id;
  return json_build_object('ok', true);
end $$;

-- Troca o link de uma célula (ex.: trocou o líder). O link antigo para de funcionar.
create or replace function admin_renovar_link(p_celula uuid) returns json
language plpgsql volatile security definer set search_path = public as $$
declare ig igrejas;
begin
  ig := _igreja_admin();
  if not exists (select 1 from celulas where id = p_celula and igreja_id = ig.id) then
    raise exception 'NAO_ENCONTRADO';
  end if;
  update celula_links set revogado = true where celula_id = p_celula and not revogado;
  perform _gerar_links(ig.id);
  return json_build_object('ok', true);
end $$;

create or replace function admin_reabrir_reuniao(p_reuniao uuid) returns json
language plpgsql volatile security definer set search_path = public as $$
declare ig igrejas;
begin
  ig := _igreja_admin();
  update reunioes r set travada = false
    from celulas c where c.id = r.celula_id and c.igreja_id = ig.id and r.id = p_reuniao;
  return json_build_object('ok', true);
end $$;

-- Tudo que o painel precisa, numa chamada só. Também gera os links do mês.
create or replace function admin_painel() returns json
language plpgsql volatile security definer set search_path = public as $$
declare ig igrejas; v_hoje date; v_ini date; v_mes date; res json;
begin
  ig := _igreja_admin();
  perform _gerar_links(ig.id);
  v_hoje := _hoje(ig.id);
  v_ini  := v_hoje - (extract(isodow from v_hoje)::int - 1);   -- segunda-feira
  v_mes  := date_trunc('month', v_hoje)::date;

  with
  cel as (select * from celulas where igreja_id = ig.id and ativa),
  reu as (select r.* from reunioes r join cel on cel.id = r.celula_id),
  pres as (select p.*, r.data, r.celula_id from presencas p join reu r on r.id = p.reuniao_id),
  vis as (select v.*, r.data from visitas v join reu r on r.id = v.reuniao_id)
  select json_build_object(
    'igreja', json_build_object('id', ig.id, 'nome', ig.nome),
    'hoje', v_hoje, 'semana_inicio', v_ini,
    'kpis', json_build_object(
      'presentes_semana', (select count(*) from pres where presente and data between v_ini and v_ini + 6),
      'presentes_anterior', (select count(*) from pres where presente and data between v_ini - 7 and v_ini - 1),
      'visitantes_semana', (select count(*) from vis where data between v_ini and v_ini + 6),
      'visitantes_retorno', (select count(*) from vis join visitantes vv on vv.id = vis.visitante_id
                              where vis.data between v_ini and v_ini + 6 and vv.visitas >= 2),
      'oferta_semana', (select coalesce(sum(oferta),0) from reu where data between v_ini and v_ini + 6),
      'oferta_mes', (select coalesce(sum(oferta),0) from reu where data >= v_mes and data < (v_mes + interval '1 month')::date),
      'enviados', (select count(distinct celula_id) from reu where data between v_ini and v_ini + 6),
      'celulas', (select count(*) from cel)),
    'semanas', (select json_agg(json_build_object('inicio', s.ini,
                   'presentes', (select count(*) from pres where presente and data between s.ini and s.ini + 6))
                   order by s.ini)
                  from (select (v_ini - (7 * g))::date ini from generate_series(0, 7) g) s),
    'celulas', coalesce((select json_agg(json_build_object(
         'id', c.id, 'nome', c.nome, 'lider_nome', c.lider_nome, 'lider_telefone', c.lider_telefone,
         'dia_semana', c.dia_semana, 'horario', c.horario, 'endereco', c.endereco,
         'token', (select token from celula_links l where l.celula_id = c.id and not l.revogado
                     and now() < l.expira_em order by l.mes desc limit 1),
         'expira_em', (select expira_em from celula_links l where l.celula_id = c.id and not l.revogado
                     and now() < l.expira_em order by l.mes desc limit 1),
         'enviou_semana', exists (select 1 from reu where reu.celula_id = c.id and data between v_ini and v_ini + 6),
         'membros', (select count(*) from membros m where m.celula_id = c.id and m.ativo),
         'presenca_mes', (select round(100.0 * count(*) filter (where presente) / nullif(count(*),0))
                            from pres where pres.celula_id = c.id and data >= v_mes))
       order by c.nome) from cel c), '[]'),
    'faltosos', coalesce((select json_agg(json_build_object('nome', m.nome, 'telefone', m.telefone,
         'celula', c.nome, 'lider_nome', c.lider_nome))
       from membros m join cel c on c.id = m.celula_id
       where m.ativo and (select count(*) from (
               select p.presente from pres p where p.membro_id = m.id order by p.data desc limit 3) u
             where not u.presente) = 3), '[]'),
    'visitantes', coalesce((select json_agg(x order by x.ultima_visita desc nulls last) from (
         select v.id, v.nome, v.telefone, v.visitas, v.ultima_visita, c.nome celula
           from visitantes v join cel c on c.id = v.celula_id
          where not v.convertido and v.visitas > 0
          order by v.ultima_visita desc nulls last limit 50) x), '[]'),
    'membros', coalesce((select json_agg(json_build_object('nome', m.nome, 'telefone', m.telefone,
         'aniversario', m.aniversario, 'funcao', m.funcao, 'celula', c.nome) order by m.nome)
       from membros m join cel c on c.id = m.celula_id where m.ativo), '[]'),
    'reunioes', coalesce((select json_agg(x order by x.data desc) from (
         select r.id, r.data, r.oferta, r.observacoes, r.travada, c.nome celula,
                (select count(*) from presencas p where p.reuniao_id = r.id and p.presente) presentes,
                (select count(*) from presencas p where p.reuniao_id = r.id) total,
                (select count(*) from visitas v where v.reuniao_id = r.id) visitantes
           from reu r join cel c on c.id = r.celula_id order by r.data desc limit 40) x), '[]')
  ) into res;
  return res;
end $$;

-- ---------- LÍDER (acesso pelo link do mês) ----------
create or replace function lider_contexto(p_token text) returns json
language plpgsql stable security definer set search_path = public as $$
declare c celulas; ig igrejas;
begin
  c := _celula_token(p_token);
  select * into ig from igrejas where id = c.igreja_id;
  return json_build_object(
    'igreja', ig.nome,
    'hoje', _hoje(ig.id),
    'celula', json_build_object('nome', c.nome, 'lider_nome', c.lider_nome, 'dia_semana', c.dia_semana,
                                'horario', c.horario, 'endereco', c.endereco),
    'expira_em', (select max(expira_em) from celula_links where token = p_token),
    'membros', coalesce((select json_agg(json_build_object('id', m.id, 'nome', m.nome, 'telefone', m.telefone,
                 'aniversario', m.aniversario, 'funcao', m.funcao) order by m.nome)
                 from membros m where m.celula_id = c.id and m.ativo), '[]'),
    'visitantes', coalesce((select json_agg(json_build_object('id', v.id, 'nome', v.nome,
                 'telefone', v.telefone, 'visitas', v.visitas) order by v.nome)
                 from visitantes v where v.celula_id = c.id and not v.convertido), '[]'),
    'historico', coalesce((select json_agg(x order by x.data desc) from (
                 select r.data, r.oferta, r.travada,
                   (select count(*) from presencas p where p.reuniao_id = r.id and p.presente) presentes,
                   (select count(*) from presencas p where p.reuniao_id = r.id) total,
                   (select count(*) from visitas v where v.reuniao_id = r.id) visitantes
                 from reunioes r where r.celula_id = c.id order by r.data desc limit 12) x), '[]')
  );
end $$;

create or replace function lider_salvar_membro(p_token text, p_id uuid, p_nome text,
  p_telefone text, p_aniversario date, p_funcao text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare c celulas; m membros;
begin
  c := _celula_token(p_token);
  if coalesce(trim(p_nome), '') = '' then raise exception 'NOME_OBRIGATORIO'; end if;
  if p_id is null then
    insert into membros (celula_id, nome, telefone, aniversario, funcao)
    values (c.id, trim(p_nome), coalesce(p_telefone,''), p_aniversario, coalesce(nullif(p_funcao,''),'Membro'))
    returning * into m;
  else
    update membros set nome = trim(p_nome), telefone = coalesce(p_telefone,''),
           aniversario = p_aniversario, funcao = coalesce(nullif(p_funcao,''),'Membro')
     where id = p_id and celula_id = c.id returning * into m;
    if m.id is null then raise exception 'NAO_ENCONTRADO'; end if;
  end if;
  return row_to_json(m);
end $$;

create or replace function lider_remover_membro(p_token text, p_id uuid) returns json
language plpgsql volatile security definer set search_path = public as $$
declare c celulas;
begin
  c := _celula_token(p_token);
  update membros set ativo = false where id = p_id and celula_id = c.id;
  return json_build_object('ok', true);
end $$;

create or replace function lider_adicionar_visitante(p_token text, p_nome text, p_telefone text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare c celulas; v visitantes;
begin
  c := _celula_token(p_token);
  if coalesce(trim(p_nome), '') = '' then raise exception 'NOME_OBRIGATORIO'; end if;
  insert into visitantes (celula_id, nome, telefone)
  values (c.id, trim(p_nome), coalesce(p_telefone,'')) returning * into v;
  return row_to_json(v);
end $$;

create or replace function lider_tornar_membro(p_token text, p_visitante uuid) returns json
language plpgsql volatile security definer set search_path = public as $$
declare c celulas; v visitantes;
begin
  c := _celula_token(p_token);
  select * into v from visitantes where id = p_visitante and celula_id = c.id and not convertido;
  if v.id is null then raise exception 'NAO_ENCONTRADO'; end if;
  insert into membros (celula_id, nome, telefone) values (c.id, v.nome, v.telefone);
  update visitantes set convertido = true where id = v.id;
  return json_build_object('ok', true);
end $$;

create or replace function lider_enviar_relatorio(p_token text, p_data date, p_presentes uuid[],
  p_visitantes uuid[], p_oferta numeric, p_observacoes text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare c celulas; v_hoje date; v_id uuid; v_trav boolean;
begin
  c := _celula_token(p_token);
  v_hoje := _hoje(c.igreja_id);
  if p_data is null or p_data > v_hoje + 1 or p_data < v_hoje - 31 then raise exception 'DATA_INVALIDA'; end if;

  select id, travada into v_id, v_trav from reunioes where celula_id = c.id and data = p_data;
  if v_id is not null and v_trav then raise exception 'JA_ENVIADO'; end if;

  if v_id is not null then
    -- relatório reaberto pela igreja: desfaz a contagem anterior e regrava
    update visitantes set visitas = greatest(visitas - 1, 0)
     where id in (select visitante_id from visitas where reuniao_id = v_id);
    delete from presencas where reuniao_id = v_id;
    delete from visitas   where reuniao_id = v_id;
    update reunioes set oferta = coalesce(p_oferta,0), observacoes = coalesce(p_observacoes,''),
           travada = true, enviado_em = now() where id = v_id;
  else
    insert into reunioes (celula_id, data, oferta, observacoes)
    values (c.id, p_data, coalesce(p_oferta,0), coalesce(p_observacoes,'')) returning id into v_id;
  end if;

  insert into presencas (reuniao_id, membro_id, presente)
  select v_id, m.id, m.id = any(coalesce(p_presentes, '{}'))
    from membros m where m.celula_id = c.id and m.ativo;

  insert into visitas (reuniao_id, visitante_id)
  select v_id, v.id from visitantes v
   where v.celula_id = c.id and v.id = any(coalesce(p_visitantes, '{}'));

  update visitantes set visitas = visitas + 1,
         primeira_visita = coalesce(primeira_visita, p_data),
         ultima_visita = greatest(coalesce(ultima_visita, p_data), p_data)
   where celula_id = c.id and id = any(coalesce(p_visitantes, '{}'));

  return json_build_object('ok', true, 'reuniao_id', v_id);
end $$;

-- ---------- PERMISSÕES ----------
revoke all on function _igreja_admin()      from public, anon, authenticated;
revoke all on function _celula_token(text)  from public, anon, authenticated;
revoke all on function _hoje(uuid)          from public, anon, authenticated;
revoke all on function _gerar_links(uuid)   from public, anon, authenticated;

revoke all on function admin_status(), admin_criar_igreja(text),
  admin_salvar_celula(uuid,text,text,text,text,text,text), admin_desativar_celula(uuid),
  admin_renovar_link(uuid), admin_reabrir_reuniao(uuid), admin_painel() from public, anon;
grant execute on function admin_status(), admin_criar_igreja(text),
  admin_salvar_celula(uuid,text,text,text,text,text,text), admin_desativar_celula(uuid),
  admin_renovar_link(uuid), admin_reabrir_reuniao(uuid), admin_painel() to authenticated;

grant execute on function lider_contexto(text), lider_salvar_membro(text,uuid,text,text,date,text),
  lider_remover_membro(text,uuid), lider_adicionar_visitante(text,text,text),
  lider_tornar_membro(text,uuid), lider_enviar_relatorio(text,date,uuid[],uuid[],numeric,text)
  to anon, authenticated;

-- =====================================================================
-- ---------- ASSINATURA (teste grátis de 7 dias + Kiwify) ----------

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

-- ---------- RELATÓRIOS (filtros e detalhes somente leitura) ----------

-- Lista de relatórios com filtro por período e por célula (nulo = sem filtro).
create or replace function admin_relatorios(p_inicio date, p_fim date, p_celula uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare ig igrejas;
begin
  ig := _igreja_admin();
  return coalesce((select json_agg(x order by x.data desc, x.celula) from (
    select r.id, r.data, r.oferta, r.observacoes, r.travada, c.id as celula_id, c.nome as celula, c.lider_nome,
           (select count(*) from presencas p where p.reuniao_id = r.id and p.presente) as presentes,
           (select count(*) from presencas p where p.reuniao_id = r.id) as total,
           (select count(*) from visitas v where v.reuniao_id = r.id) as visitantes
      from reunioes r join celulas c on c.id = r.celula_id
     where c.igreja_id = ig.id
       and (p_inicio is null or r.data >= p_inicio)
       and (p_fim is null or r.data <= p_fim)
       and (p_celula is null or c.id = p_celula)
     order by r.data desc
     limit 300) x), '[]');
end $$;

-- Tudo de um relatório: presença de cada membro, visitantes do dia, oferta e observações.
create or replace function admin_relatorio_detalhe(p_reuniao uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare ig igrejas; r reunioes; c celulas;
begin
  ig := _igreja_admin();
  select * into r from reunioes where id = p_reuniao;
  select * into c from celulas where id = r.celula_id and igreja_id = ig.id;
  if r.id is null or c.id is null then raise exception 'NAO_ENCONTRADO'; end if;
  return json_build_object(
    'id', r.id, 'data', r.data, 'oferta', r.oferta, 'observacoes', r.observacoes,
    'travada', r.travada, 'enviado_em', r.enviado_em,
    'celula', json_build_object('nome', c.nome, 'lider_nome', c.lider_nome, 'lider_telefone', c.lider_telefone,
                                'dia_semana', c.dia_semana, 'horario', c.horario, 'endereco', c.endereco),
    'membros', coalesce((select json_agg(json_build_object('nome', m.nome, 'funcao', m.funcao,
                 'telefone', m.telefone, 'presente', p.presente) order by p.presente desc, m.nome)
               from presencas p join membros m on m.id = p.membro_id where p.reuniao_id = r.id), '[]'),
    'visitantes', coalesce((select json_agg(json_build_object('nome', v.nome, 'telefone', v.telefone,
                 'visita_n', (select count(*) from visitas v2 join reunioes r2 on r2.id = v2.reuniao_id
                               where v2.visitante_id = v.id and r2.data <= r.data)) order by v.nome)
               from visitas vi join visitantes v on v.id = vi.visitante_id where vi.reuniao_id = r.id), '[]')
  );
end $$;

revoke all on function admin_relatorios(date, date, uuid), admin_relatorio_detalhe(uuid) from public, anon;
grant execute on function admin_relatorios(date, date, uuid), admin_relatorio_detalhe(uuid) to authenticated;
