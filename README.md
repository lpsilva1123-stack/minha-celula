# Minha Célula

Relatório de célula em 1 minuto para o líder e painel completo para a igreja.

- `index.html` — o app inteiro (tela do líder + painel da igreja). Sem configurar, abre em modo demonstração.
- `schema.sql` — banco de dados do Supabase (tabelas, segurança e funções). Cada célula tem um link fixo para o líder.

## Colocar no ar

1. Supabase: crie o projeto, abra **SQL Editor**, cole todo o `schema.sql` e rode.
2. Em `index.html`, preencha `SUPABASE_URL` e `SUPABASE_ANON_KEY` (chave pública *anon* ou *publishable*, nunca a *service_role*).
3. GitHub Pages: **Settings > Pages > Deploy from a branch > main / (root) > Save**.

O app fica em `https://lpsilva1123-stack.github.io/minha-celula/`.
