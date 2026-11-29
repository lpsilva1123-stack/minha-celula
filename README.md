# Minha Célula

Relatório de célula em 1 minuto para o líder e painel completo para a igreja.

- `index.html` — o app inteiro (tela do líder + painel da igreja). Sem configurar, abre em modo demonstração.
- `schema.sql` — banco de dados do Supabase (tabelas, segurança e funções). Cada célula tem um link fixo para o líder.

## Colocar no ar

1. Supabase: crie o projeto, abra **SQL Editor**, cole todo o `schema.sql` e rode.
2. Em `index.html`, preencha `SUPABASE_URL` e `SUPABASE_ANON_KEY` (chave pública *anon* ou *publishable*, nunca a *service_role*).
3. GitHub Pages: **Settings > Pages > Deploy from a branch > main / (root) > Save**.

Endereços: página de vendas em `https://minha-celula.online/` e app em `https://minha-celula.online/app/`.

## Assinatura (Kiwify)

- Cada igreja ganha 7 dias de teste grátis. Depois disso, o painel e os links dos líderes ficam bloqueados até a assinatura.
- `supabase/functions/kiwify-webhook` recebe os avisos da Kiwify e libera o acesso pelo e-mail usado na compra.
- Planos: mensal R$ 49,90 e anual R$ 479. Configure em `index.html` os links `KIWIFY_MENSAL` e `KIWIFY_ANUAL` e, no Supabase, o segredo `KIWIFY_TOKEN` (token do webhook da Kiwify).
