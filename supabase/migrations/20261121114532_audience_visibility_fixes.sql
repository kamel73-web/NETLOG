create or replace function private.can_view_freight_offer(p_offer_id bigint)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, auth
as $$
  select exists (
    select 1
    from public.freight_offers as o
    where o.id = p_offer_id
      and (
        o.donneur_ordre_id = auth.uid()
        or coalesce(public.is_admin(), false)
        or coalesce(o.audience, 'public') = 'public'
        or exists (
          select 1 from public.missions as m
          where m.offer_id = o.id
            and (m.transporteur_id = auth.uid() or m.chauffeur_id = auth.uid())
        )
        or (
          coalesce(o.audience, '') in ('own_fleet', 'own_fleet_and_affiliates')
          and exists (
            select 1
            from public.profiles as driver
            where driver.id = auth.uid()
              and driver.transporteur_id = o.donneur_ordre_id
              and driver.role::text = 'chauffeur'
              and driver.is_active is true
          )
        )
        or (
          coalesce(o.audience, '') in ('affiliates', 'own_fleet_and_affiliates')
          and exists (
            select 1
            from public.freight_offer_audience_carriers as recipient
            where recipient.offer_id = o.id
              and recipient.carrier_id = auth.uid()
              and exists (
                select 1
                from public.my_affiliations() as affiliation
                where affiliation.owner_id::text = o.donneur_ordre_id::text
                  and affiliation.statut::text = 'accepte'
              )
          )
        )
      )
  );
$$;

revoke all on function private.can_view_freight_offer(bigint) from public;
grant execute on function private.can_view_freight_offer(bigint) to anon, authenticated;

drop policy if exists freight_offers_insert_public_only_direct on public.freight_offers;
create policy freight_offers_insert_public_only_direct
  on public.freight_offers
  as restrictive
  for insert
  to authenticated
  with check (
    coalesce(public.is_admin(), false)
    or (coalesce(audience, 'public') = 'public' and coalesce(visibility::text, 'public') = 'public')
  );;
