-- Adicionar role admin com o ID correto do usuário
-- [Reconciliação 2026-12 — ver supabase/MIGRATIONS_RECONCILIATION.md]
-- Original: INSERT ... VALUES (...) incondicional, que viola a FK user_roles -> auth.users
-- num banco sem esse usuário. Agora só insere se o usuário existir (no-op num banco vazio;
-- num banco restaurado o papel já vem com os dados).
INSERT INTO public.user_roles (user_id, role)
SELECT '74f96059-bf84-4e03-88a8-68868615642a'::uuid, 'admin'::app_role
WHERE EXISTS (SELECT 1 FROM auth.users WHERE id = '74f96059-bf84-4e03-88a8-68868615642a'::uuid)
ON CONFLICT (user_id, role) DO NOTHING;
