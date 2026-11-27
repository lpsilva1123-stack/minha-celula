-- MINHA CÉLULA — PARTE 3 de 3 (funções do líder e permissões). Rode por último.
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
