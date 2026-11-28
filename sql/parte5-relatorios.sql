-- MINHA CÉLULA — PARTE 5 (filtros de relatórios e detalhes somente leitura)
-- Pode rodar de novo sem problema.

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
