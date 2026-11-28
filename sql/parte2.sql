-- MINHA CÉLULA — PARTE 2 de 3 (funções da igreja). Rode depois da parte 1.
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

