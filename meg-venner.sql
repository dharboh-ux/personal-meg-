begin;
create table if not exists public.meg_profiles (
 user_id uuid primary key references auth.users(id) on delete cascade,
 username text not null unique check (username ~ '^[a-z0-9_]{3,30}$')
);
create table if not exists public.meg_friendships (
 id uuid primary key default gen_random_uuid(),
 sender uuid not null references public.meg_profiles(user_id) on delete cascade,
 recipient uuid not null references public.meg_profiles(user_id) on delete cascade,
 state text not null default 'pending' check (state in ('pending','accepted')),
 check (sender <> recipient)
);
create unique index if not exists meg_friend_pair on public.meg_friendships ((least(sender,recipient)), (greatest(sender,recipient)));
alter table public.meg_profiles enable row level security;
alter table public.meg_friendships enable row level security;
revoke all on public.meg_profiles, public.meg_friendships from public, anon, authenticated;

create or replace function public.meg_set_username(p_username text) returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); n text := lower(trim(p_username));
begin
 if me is null then raise exception 'Logg inn først'; end if;
 if n is null or n !~ '^[a-z0-9_]{3,30}$' then raise exception 'Bruk 3–30 bokstaver, tall eller understrek'; end if;
 insert into public.meg_profiles(user_id,username) values(me,n)
 on conflict(user_id) do update set username=excluded.username;
 return n;
exception when unique_violation then raise exception 'Brukernavnet er opptatt';
end; $$;

create or replace function public.meg_friends() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); result jsonb;
begin
 if me is null then raise exception 'Logg inn først'; end if;
 select jsonb_build_object('username',coalesce((select p.username from public.meg_profiles p where p.user_id=me),''), 'friends',coalesce((
 select jsonb_agg(jsonb_build_object('id',f.id,'username',p.username,'state',f.state,'incoming',f.recipient=me) order by p.username)
 from public.meg_friendships f join public.meg_profiles p on p.user_id=case when f.sender=me then f.recipient else f.sender end
 where f.sender=me or f.recipient=me),'[]'::jsonb)) into result;
 return result;
end; $$;

create or replace function public.meg_request(p_username text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); target uuid;
begin
 if me is null then raise exception 'Logg inn først'; end if;
 if not exists(select 1 from public.meg_profiles where user_id=me) then raise exception 'Lagre eget brukernavn først'; end if;
 select user_id into target from public.meg_profiles where username=lower(trim(p_username));
 if target is null then raise exception 'Fant ingen med dette brukernavnet'; end if;
 if target=me then raise exception 'Du kan ikke legge til deg selv'; end if;
 insert into public.meg_friendships(sender,recipient) values(me,target) on conflict do nothing;
 if not found then raise exception 'Dere er allerede venner eller har en forespørsel'; end if;
end; $$;

create or replace function public.meg_friend_action(p_id uuid,p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
 if me is null then raise exception 'Logg inn først'; end if;
 if p_action='accept' then
  update public.meg_friendships set state='accepted' where id=p_id and recipient=me and state='pending';
 elsif p_action='remove' then
  delete from public.meg_friendships where id=p_id and (sender=me or recipient=me);
 else raise exception 'Ugyldig handling'; end if;
 if not found then raise exception 'Forespørselen finnes ikke eller du har ikke tilgang'; end if;
end; $$;

revoke all on function public.meg_set_username(text), public.meg_friends(), public.meg_request(text), public.meg_friend_action(uuid,text) from public, anon, authenticated;
grant execute on function public.meg_set_username(text), public.meg_friends(), public.meg_request(text), public.meg_friend_action(uuid,text) to authenticated;
commit;
