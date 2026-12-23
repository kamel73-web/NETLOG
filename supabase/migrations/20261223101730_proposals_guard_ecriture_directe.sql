cat > supabase/migrations/20261223101730_proposals_guard_ecriture_directe.sql << 'EOF'
-- Les statuts des propositions ne changent que par les fonctions serveur.
-- Exception : un transporteur peut retirer sa propre proposition en attente.
create or replace function public.guard_proposal_direct_write()
returns trigger language plpgsql set search_path = public as $g$
begin
  if current_user not in ('authenticated', 'anon') or coalesce(is_admin(), false) then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.status = 'en_attente' and new.cloture_motif is null then return new; end if;
  elsif old.status = 'en_attente' and new.status = 'retiree' and old.transporteur_id = auth.uid()
    and (to_jsonb(new) - 'status' - 'updated_at') = (to_jsonb(old) - 'status' - 'updated_at') then
    return new;
  end if;
  raise exception 'Écriture directe interdite sur les propositions.' using errcode = '42501';
end $g$;

drop trigger if exists trg_a_guard_proposal on public.proposals;
create trigger trg_a_guard_proposal before insert or update on public.proposals
  for each row execute function public.guard_proposal_direct_write();
EOF
git add supabase/migrations
git commit -m "Securise les propositions"
git push
