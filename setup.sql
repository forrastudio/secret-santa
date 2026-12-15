-- Secret Santa: paste all of this into Supabase > SQL Editor > New query > Run.
-- Only adds new kk_ tables and functions. Safe to run again.
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.kk_groups(
  id uuid primary key default gen_random_uuid(), code text unique not null, pass_hash text not null,
  title text not null, party_date date, party_time text default '', place text default '', budget text default '',
  theme text default '', note text default '', drawn boolean not null default false, revealed boolean not null default false,
  fails int not null default 0, locked_until timestamptz, created_at timestamptz not null default now());
create table if not exists public.kk_people(
  id uuid primary key default gen_random_uuid(), group_id uuid not null references public.kk_groups on delete cascade,
  name text not null, house text not null default '', pin_hash text, likes text not null default '', sizes text not null default '',
  avoid text not null default '', gift text not null default 'none', baby_id uuid references public.kk_people on delete set null,
  opened boolean not null default false, fails int not null default 0, locked_until timestamptz, created_at timestamptz not null default clock_timestamp());
create table if not exists public.kk_wishes(
  id uuid primary key default gen_random_uuid(), person_id uuid not null references public.kk_people on delete cascade,
  title text not null, link text not null default '', note text not null default '', top boolean not null default false,
  created_at timestamptz not null default clock_timestamp());
create table if not exists public.kk_notes(
  id uuid primary key default gen_random_uuid(), giver_id uuid not null references public.kk_people on delete cascade,
  from_giver boolean not null, body text not null, created_at timestamptz not null default clock_timestamp());
create table if not exists public.kk_sessions(
  token uuid primary key default gen_random_uuid(), group_id uuid not null references public.kk_groups on delete cascade,
  person_id uuid references public.kk_people on delete cascade, created_at timestamptz not null default now());

-- Organizers, themes and votes
create table if not exists public.kk_hosts(
  id uuid primary key default gen_random_uuid(), name text not null, pass_hash text not null,
  fails int not null default 0, locked_until timestamptz, created_at timestamptz not null default now());
alter table public.kk_hosts add column if not exists code_hash text;
create unique index if not exists kk_hosts_name on public.kk_hosts(lower(name));
alter table public.kk_groups add column if not exists host_id uuid references public.kk_hosts on delete cascade;
alter table public.kk_groups add column if not exists voting boolean not null default false;
alter table public.kk_groups add column if not exists self_join boolean not null default true;
alter table public.kk_people add column if not exists self_added boolean not null default false;
alter table public.kk_groups alter column pass_hash drop not null;
alter table public.kk_sessions add column if not exists host_id uuid references public.kk_hosts on delete cascade;
alter table public.kk_sessions alter column group_id drop not null;
create table if not exists public.kk_themes(
  id uuid primary key default gen_random_uuid(), group_id uuid not null references public.kk_groups on delete cascade,
  person_id uuid references public.kk_people on delete set null, title text not null, created_at timestamptz not null default clock_timestamp());
create table if not exists public.kk_votes(
  person_id uuid primary key references public.kk_people on delete cascade, theme_id uuid not null references public.kk_themes on delete cascade);

-- A custom link ending, like /SouthAd2026
alter table public.kk_groups add column if not exists slug text;
create unique index if not exists kk_groups_slug on public.kk_groups(lower(slug));

-- One tiny face photo per person (kept apart so everything else stays light)
create table if not exists public.kk_faces(person_id uuid primary key references public.kk_people on delete cascade, data text not null, at timestamptz not null default clock_timestamp());

-- Indexes: keep lookups quick however many groups there are.
create index if not exists kk_i_people on public.kk_people(group_id);
create index if not exists kk_i_baby on public.kk_people(baby_id);
create index if not exists kk_i_wishes on public.kk_wishes(person_id);
create index if not exists kk_i_notes on public.kk_notes(giver_id);
create index if not exists kk_i_themes on public.kk_themes(group_id);
create index if not exists kk_i_votes on public.kk_votes(theme_id);
create index if not exists kk_i_groups on public.kk_groups(host_id);
create index if not exists kk_i_sess_h on public.kk_sessions(host_id);
create index if not exists kk_i_sess_p on public.kk_sessions(person_id);
create index if not exists kk_i_sess_g on public.kk_sessions(group_id);

-- Clear older versions of these functions so this file can be run again after an update.
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname ~ '^kk_' loop execute 'drop function '||f; end loop; end $$;

-- Nobody can read the tables directly. Everything goes through the functions below.
alter table public.kk_groups enable row level security;
alter table public.kk_people enable row level security;
alter table public.kk_wishes enable row level security;
alter table public.kk_notes enable row level security;
alter table public.kk_sessions enable row level security;
alter table public.kk_hosts enable row level security;
alter table public.kk_faces enable row level security;
alter table public.kk_themes enable row level security;
alter table public.kk_votes enable row level security;
revoke all on public.kk_groups, public.kk_people, public.kk_wishes, public.kk_notes, public.kk_sessions, public.kk_hosts, public.kk_themes, public.kk_votes, public.kk_faces from anon, authenticated;

create or replace function public.kk__me(p_token uuid) returns public.kk_people language plpgsql security definer set search_path=public,extensions as $$
declare r public.kk_people; begin
  select p.* into r from kk_sessions s join kk_people p on p.id=s.person_id where s.token=p_token;
  if r.id is null then raise exception 'Please sign in again.'; end if; return r; end $$;
create or replace function public.kk__host(p_admin uuid) returns public.kk_hosts language plpgsql security definer set search_path=public,extensions as $$
declare r public.kk_hosts; begin
  select h.* into r from kk_sessions s join kk_hosts h on h.id=s.host_id where s.token=p_admin;
  if r.id is null then raise exception 'Please sign in as organizer again.'; end if; return r; end $$;
create or replace function public.kk__adm(p_admin uuid, p_code text) returns public.kk_groups language plpgsql security definer set search_path=public,extensions as $$
declare r public.kk_groups; h public.kk_hosts := kk__host(p_admin); begin
  select * into r from kk_groups where code=p_code and host_id=h.id;
  if r.id is null then raise exception 'This is not one of your exchanges.'; end if; return r; end $$;
create or replace function public.kk__name(p text) returns text language plpgsql immutable as $$
begin p := left(trim(coalesce(p,'')),40); if p='' then raise exception 'Please type a name.'; end if; return p; end $$;

-- Recovery codes: shown once, stored only as a hash.
create or replace function public.kk__new_code(p_host uuid) returns text language plpgsql security definer set search_path=public,extensions as $$
declare a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; b bytea := gen_random_bytes(12); c text := ''; begin
  for i in 0..11 loop c := c||substr(a,1+get_byte(b,i)%31,1); end loop;
  update kk_hosts set code_hash=crypt(c,gen_salt('bf')) where id=p_host;
  return substr(c,1,4)||'-'||substr(c,5,4)||'-'||substr(c,9,4); end $$;
-- For the site owner only, from the SQL Editor, when someone lost their password AND their code:
--   select kk__owner_reset('Organizer name');
create or replace function public.kk__owner_reset(p_name text) returns text language plpgsql security definer set search_path=public,extensions as $$
declare h uuid; begin
  select id into h from kk_hosts where lower(name)=lower(trim(p_name));
  if h is null then raise exception 'No organizer with that name.'; end if;
  update kk_hosts set fails=0,locked_until=null where id=h; return kk__new_code(h); end $$;
create or replace function public.kk_host_reset(p_name text, p_code text, p_pass text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h kk_hosts; t uuid; c text := upper(regexp_replace(coalesce(p_code,''),'[^A-Za-z0-9]','','g')); begin
  if length(coalesce(p_pass,''))<8 then raise exception 'Use at least 8 characters for the password.'; end if;
  select * into h from kk_hosts where lower(name)=lower(trim(coalesce(p_name,''))) for update;
  if h.id is null then return json_build_object('error','That name and recovery code do not match.'); end if;
  if h.locked_until>now() then return json_build_object('error','Too many tries. Wait 10 minutes, then try again.'); end if;
  if h.code_hash is null or crypt(c,h.code_hash)<>h.code_hash then
    update kk_hosts set fails=case when h.fails>=9 then 0 else h.fails+1 end, locked_until=case when h.fails>=9 then now()+interval '10 minutes' end where id=h.id;
    return json_build_object('error','That name and recovery code do not match.'); end if;
  update kk_hosts set pass_hash=crypt(p_pass,gen_salt('bf')),fails=0,locked_until=null where id=h.id;
  delete from kk_sessions where host_id=h.id;
  insert into kk_sessions(host_id) values(h.id) returning token into t;
  return json_build_object('token',t,'code',kk__new_code(h.id)); end $$;
create or replace function public.kk_host_code(p_admin uuid, p_pass text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h kk_hosts := kk__host(p_admin); begin
  if h.locked_until>now() then return json_build_object('error','Too many tries. Wait 10 minutes, then try again.'); end if;
  if crypt(coalesce(p_pass,''),h.pass_hash)<>h.pass_hash then
    update kk_hosts set fails=case when h.fails>=9 then 0 else h.fails+1 end, locked_until=case when h.fails>=9 then now()+interval '10 minutes' end where id=h.id;
    return json_build_object('error','That password is not right.'); end if;
  return json_build_object('code',kk__new_code(h.id)); end $$;

create or replace function public.kk_host_new(p_name text, p_pass text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h uuid; t uuid; n text := kk__name(p_name); begin
  if (select count(*) from kk_hosts where created_at>now()-interval '1 hour')>=20 then raise exception 'Too many new organizers right now. Try again in an hour.'; end if;
  if length(coalesce(p_pass,''))<8 then raise exception 'Use at least 8 characters for the password.'; end if;
  if exists(select 1 from kk_hosts where lower(name)=lower(n)) then raise exception 'That organizer name is taken. Sign in, or pick another name.'; end if;
  insert into kk_hosts(name,pass_hash) values(n,crypt(p_pass,gen_salt('bf'))) returning id into h;
  insert into kk_sessions(host_id) values(h) returning token into t;
  return json_build_object('token',t,'code',kk__new_code(h)); end $$;
create or replace function public.kk_host_login(p_name text, p_pass text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h kk_hosts; t uuid; begin
  select * into h from kk_hosts where lower(name)=lower(trim(coalesce(p_name,''))) for update;
  if h.id is null then return json_build_object('error','That name and password do not match.'); end if;
  if h.locked_until>now() then return json_build_object('error','Too many tries. Wait 10 minutes, then try again.'); end if;
  if crypt(coalesce(p_pass,''),h.pass_hash)<>h.pass_hash then
    update kk_hosts set fails=case when h.fails>=9 then 0 else h.fails+1 end, locked_until=case when h.fails>=9 then now()+interval '10 minutes' end where id=h.id;
    return json_build_object('error','That name and password do not match.'); end if;
  update kk_hosts set fails=0,locked_until=null where id=h.id;
  insert into kk_sessions(host_id) values(h.id) returning token into t;
  return json_build_object('token',t); end $$;
create or replace function public.kk_host_out(p_admin uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
begin delete from kk_sessions where token=p_admin and host_id is not null; end $$;
create or replace function public.kk_host_list(p_admin uuid) returns json language plpgsql stable security definer set search_path=public,extensions as $$
declare h kk_hosts := kk__host(p_admin); begin
  return json_build_object('name',h.name,'has_code',h.code_hash is not null,'groups',(select coalesce(json_agg(json_build_object('code',g.code,'slug',g.slug,'title',g.title,'date',g.party_date,'place',g.place,'theme',g.theme,'voting',g.voting,'drawn',g.drawn,'revealed',g.revealed,
    'people',x.n,'wished',x.w,'bought',x.b) order by g.party_date nulls last,g.created_at),'[]') from kk_groups g
    cross join lateral (select count(*) n, count(*) filter(where exists(select 1 from kk_wishes w where w.person_id=p.id)) w, count(*) filter(where p.gift<>'none') b from kk_people p where p.group_id=g.id) x where g.host_id=h.id)); end $$;
create or replace function public.kk_create(p_admin uuid, p_title text, p_date date, p_copy text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h kk_hosts := kk__host(p_admin); g kk_groups; c kk_groups; begin
  if trim(coalesce(p_title,''))='' then raise exception 'Give your exchange a name.'; end if;
  if (select count(*) from kk_groups where host_id=h.id)>=50 then raise exception 'That is 50 exchanges. Delete an old one first.'; end if;
  insert into kk_groups(code,title,party_date,host_id) values(encode(gen_random_bytes(6),'hex'),left(trim(p_title),60),p_date,h.id) returning * into g;
  if coalesce(p_copy,'')<>'' then c := kk__adm(p_admin,p_copy);
    insert into kk_people(group_id,name,house) select g.id,name,house from kk_people where group_id=c.id order by created_at; end if;
  return json_build_object('code',g.code); end $$;
create or replace function public.kk_group_del(p_admin uuid, p_code text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin delete from kk_groups where id=g.id; end $$;

create or replace function public.kk_voting(p_admin uuid, p_code text, p_on boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  update kk_groups set voting=p_on, theme=case when p_on then '' else theme end where id=g.id; end $$;
create or replace function public.kk_theme_add(p_code text, p_token uuid, p_admin uuid, p_title text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups; m kk_people; t text := left(trim(coalesce(p_title,'')),60); begin
  if p_admin is not null then g := kk__adm(p_admin,p_code);
  else m := kk__me(p_token); select * into g from kk_groups where id=m.group_id and code=p_code;
    if g.id is null then raise exception 'Please sign in again.'; end if;
    if not g.voting then raise exception 'Theme voting is closed.'; end if;
    if (select count(*) from kk_themes where person_id=m.id)>=3 then raise exception 'You can suggest up to 3 themes.'; end if; end if;
  if t='' then raise exception 'Type a theme first.'; end if;
  if (select count(*) from kk_themes where group_id=g.id)>=20 then raise exception 'That is 20 themes already.'; end if;
  if exists(select 1 from kk_themes where group_id=g.id and lower(title)=lower(t)) then raise exception 'That theme is already on the list.'; end if;
  insert into kk_themes(group_id,person_id,title) values(g.id,m.id,t); end $$;
create or replace function public.kk_theme_del(p_admin uuid, p_code text, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin delete from kk_themes where id=p_id and group_id=g.id; end $$;
create or replace function public.kk_theme_pick(p_admin uuid, p_code text, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); t text; begin
  select title into t from kk_themes where id=p_id and group_id=g.id;
  if t is null then raise exception 'That theme was removed.'; end if;
  update kk_groups set theme=t,voting=false where id=g.id; end $$;
create or replace function public.kk_vote(p_token uuid, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); begin
  if not exists(select 1 from kk_groups where id=m.group_id and voting) then raise exception 'Theme voting is closed.'; end if;
  if not exists(select 1 from kk_themes where id=p_id and group_id=m.group_id) then raise exception 'That theme was removed. Pick another.'; end if;
  insert into kk_votes(person_id,theme_id) values(m.id,p_id) on conflict(person_id) do update set theme_id=excluded.theme_id; end $$;

create or replace function public.kk_login(p_code text, p_person uuid, p_pin text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare p kk_people; t uuid; begin
  select x.* into p from kk_people x join kk_groups g on g.id=x.group_id where g.code=p_code and x.id=p_person for update of x;
  if p.id is null then return json_build_object('error','That name is no longer on the list.'); end if;
  if coalesce(p_pin,'') !~ '^[0-9]{4}$' then return json_build_object('error','The PIN is 4 numbers.'); end if;
  if p.locked_until>now() then return json_build_object('error','Too many tries. Wait 10 minutes, or ask the organizer to reset your PIN.'); end if;
  if p.pin_hash is null then update kk_people set pin_hash=crypt(p_pin,gen_salt('bf')) where id=p.id;
  elsif crypt(p_pin,p.pin_hash)<>p.pin_hash then
    update kk_people set fails=case when p.fails>=4 then 0 else p.fails+1 end, locked_until=case when p.fails>=4 then now()+interval '10 minutes' end where id=p.id;
    return json_build_object('error','That PIN is not right.'); end if;
  update kk_people set fails=0,locked_until=null where id=p.id;
  insert into kk_sessions(group_id,person_id) values(p.group_id,p.id) returning token into t;
  return json_build_object('token',t); end $$;

-- People can add themselves from the link until names are drawn, unless the organizer turns it off.
create or replace function public.kk_join(p_code text, p_name text, p_pin text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups; n text := regexp_replace(kk__name(p_name),'\s+',' ','g'); p uuid; t uuid; begin
  select * into g from kk_groups where code=p_code for update;
  if g.id is null then raise exception 'This exchange was not found.'; end if;
  if g.drawn then raise exception 'Names are already drawn. Ask your organizer to add you.'; end if;
  if not g.self_join then raise exception 'Ask your organizer to add you.'; end if;
  if coalesce(p_pin,'') !~ '^[0-9]{4}$' then raise exception 'The PIN is 4 numbers.'; end if;
  if exists(select 1 from kk_people where group_id=g.id and lower(name)=lower(n)) then raise exception '% is already on the list. If that is you, tap that present. If not, add a last initial.',n; end if;
  if (select count(*) from kk_people where group_id=g.id)>=60 then raise exception 'The list is full. Ask your organizer.'; end if;
  insert into kk_people(group_id,name,pin_hash,self_added) values(g.id,n,crypt(p_pin,gen_salt('bf')),true) returning id into p;
  insert into kk_sessions(group_id,person_id) values(g.id,p) returning token into t;
  return json_build_object('token',t); end $$;

create or replace function public.kk_state(p_code text, p_token uuid default null, p_admin uuid default null) returns json language plpgsql stable security definer set search_path=public,extensions as $$
declare g kk_groups; m kk_people; a boolean; begin
  select * into g from kk_groups where code=p_code;
  if g.id is null then select * into g from kk_groups where lower(slug)=lower(p_code); end if;
  if g.id is null then return json_build_object('error','This exchange was not found. Check the link.'); end if;
  select p.* into m from kk_sessions s join kk_people p on p.id=s.person_id where s.token=p_token and s.group_id=g.id;
  a := exists(select 1 from kk_sessions where token=p_admin and host_id=g.host_id);
  return json_build_object('code',g.code,'slug',g.slug,
    'group',json_build_object('title',g.title,'date',g.party_date,'time',g.party_time,'place',g.place,'budget',g.budget,'theme',g.theme,'voting',g.voting,'self_join',g.self_join,'note',g.note,'drawn',g.drawn,'revealed',g.revealed),
    'people',(select coalesce(json_agg(json_build_object('id',p.id,'name',p.name,'joined',p.pin_hash is not null,'face',(select floor(extract(epoch from f.at)*1000) from kk_faces f where f.person_id=p.id),
        'wishes',(select count(*) from kk_wishes w where w.person_id=p.id),
        'likes',case when m.id is not null then p.likes end,'sizes',case when m.id is not null then p.sizes end,'avoid',case when m.id is not null then p.avoid end,
        'house',case when a then p.house end,'self_added',case when a then p.self_added end,'opened',case when a then p.opened end,'gift',case when a then p.gift end) order by p.created_at),'[]') from kk_people p where p.group_id=g.id),
    'me',case when m.id is not null then json_build_object('id',m.id,'name',m.name,'opened',m.opened,'gift',m.gift,'baby',case when m.opened then m.baby_id end) end,
    'wishes',case when m.id is not null then (select coalesce(json_agg(json_build_object('id',w.id,'person',w.person_id,'title',w.title,'link',w.link,'note',w.note,'top',w.top) order by w.top desc,w.created_at),'[]') from kk_wishes w join kk_people p on p.id=w.person_id where p.group_id=g.id) else '[]' end,
    'to_baby',case when m.opened then (select coalesce(json_agg(json_build_object('mine',n.from_giver,'body',n.body) order by n.created_at),'[]') from kk_notes n where n.giver_id=m.id) else '[]' end,
    'to_mommy',case when m.id is not null then (select coalesce(json_agg(json_build_object('mine',not n.from_giver,'body',n.body) order by n.created_at),'[]') from kk_notes n join kk_people q on q.id=n.giver_id where q.baby_id=m.id) else '[]' end,
    'pairs',case when g.revealed and (m.id is not null or a) then (select coalesce(json_agg(json_build_object('giver',p.id,'baby',p.baby_id) order by p.created_at),'[]') from kk_people p where p.group_id=g.id and p.baby_id is not null) else '[]' end,
    'themes',case when m.id is not null or a then (select coalesce(json_agg(json_build_object('id',t.id,'title',t.title,'votes',(select count(*) from kk_votes v where v.theme_id=t.id),
        'mine',exists(select 1 from kk_votes v where v.theme_id=t.id and v.person_id=m.id)) order by t.created_at),'[]') from kk_themes t where t.group_id=g.id) else '[]' end,
    'admin',a); end $$;

create or replace function public.kk_me_save(p_token uuid, p_likes text, p_sizes text, p_avoid text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); begin
  update kk_people set likes=left(trim(coalesce(p_likes,'')),300),sizes=left(trim(coalesce(p_sizes,'')),200),avoid=left(trim(coalesce(p_avoid,'')),300) where id=m.id; end $$;
-- A person sets their own face photo; the organizer can set anyone's. '' removes it.
create or replace function public.kk_face_save(p_code text, p_token uuid, p_admin uuid, p_id uuid, p_pic text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups; w uuid; begin
  if p_id is null then w := (kk__me(p_token)).id; else g := kk__adm(p_admin,p_code); select id into w from kk_people where id=p_id and group_id=g.id; end if;
  if w is null then raise exception 'That name is no longer on the list.'; end if;
  if coalesce(p_pic,'')='' then delete from kk_faces where person_id=w; return; end if;
  if length(p_pic)>24000 or p_pic !~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+=*$' then raise exception 'That photo did not work. Try another one.'; end if;
  insert into kk_faces(person_id,data) values(w,p_pic) on conflict(person_id) do update set data=excluded.data,at=clock_timestamp(); end $$;
create or replace function public.kk_faces_get(p_code text, p_ids uuid[]) returns json language plpgsql stable security definer set search_path=public,extensions as $$
begin return (select coalesce(json_object_agg(p.id,f.data),'{}') from kk_faces f join kk_people p on p.id=f.person_id join kk_groups g on g.id=p.group_id where g.code=p_code and p.id=any(p_ids)); end $$;
create or replace function public.kk_wish_save(p_token uuid, p_id uuid, p_title text, p_link text, p_note text, p_top boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); l text := left(trim(coalesce(p_link,'')),600); begin
  if trim(coalesce(p_title,''))='' then raise exception 'What would you like? Type the gift.'; end if;
  if l<>'' and l !~* '^https?://' then raise exception 'The link should start with https://'; end if;
  if p_id is null then
    if (select count(*) from kk_wishes where person_id=m.id)>=20 then raise exception 'That is 20 wishes already. Remove one first.'; end if;
    insert into kk_wishes(person_id,title,link,note,top) values(m.id,left(trim(p_title),90),l,left(trim(coalesce(p_note,'')),160),coalesce(p_top,false));
  else update kk_wishes set title=left(trim(p_title),90),link=l,note=left(trim(coalesce(p_note,'')),160),top=coalesce(p_top,false) where id=p_id and person_id=m.id; end if; end $$;
create or replace function public.kk_wish_del(p_token uuid, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); begin delete from kk_wishes where id=p_id and person_id=m.id; end $$;
create or replace function public.kk_open(p_token uuid) returns json language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); begin
  if m.baby_id is null then raise exception 'Names have not been drawn yet.'; end if;
  update kk_people set opened=true where id=m.id;
  return (select json_build_object('name',name) from kk_people where id=m.baby_id); end $$;
create or replace function public.kk_gift(p_token uuid, p_gift text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); begin
  if p_gift not in('none','bought','wrapped') then raise exception 'Unknown gift status.'; end if;
  update kk_people set gift=p_gift where id=m.id; end $$;
create or replace function public.kk_note(p_token uuid, p_to_baby boolean, p_body text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare m kk_people := kk__me(p_token); gv uuid; begin
  if trim(coalesce(p_body,''))='' then raise exception 'Type a message first.'; end if;
  if p_to_baby then if m.opened then gv := m.id; end if; else select id into gv from kk_people where baby_id=m.id; end if;
  if gv is null then raise exception 'Names have not been drawn yet.'; end if;
  if (select count(*) from kk_notes where giver_id=gv)>=100 then raise exception 'This chat is full.'; end if;
  insert into kk_notes(giver_id,from_giver,body) values(gv,p_to_baby,left(trim(p_body),300)); end $$;

create or replace function public.kk_group_save(p_admin uuid, p_code text, p_title text, p_date date, p_time text, p_place text, p_budget text, p_theme text, p_note text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  if trim(coalesce(p_title,''))='' then raise exception 'Give your exchange a name.'; end if;
  update kk_groups set title=left(trim(p_title),60),party_date=p_date,party_time=left(trim(coalesce(p_time,'')),40),place=left(trim(coalesce(p_place,'')),100),budget=left(trim(coalesce(p_budget,'')),60),theme=left(trim(coalesce(p_theme,'')),80),note=left(trim(coalesce(p_note,'')),400) where id=g.id; end $$;
create or replace function public.kk_person_save(p_admin uuid, p_code text, p_id uuid, p_name text, p_house text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); n text := kk__name(p_name); begin
  if exists(select 1 from kk_people where group_id=g.id and lower(name)=lower(n) and id is distinct from p_id) then raise exception '% is already on the list.',n; end if;
  if p_id is null then
    if g.drawn then raise exception 'Names are already drawn. Undo the draw first.'; end if;
    if (select count(*) from kk_people where group_id=g.id)>=60 then raise exception 'The limit is 60 people.'; end if;
    insert into kk_people(group_id,name,house) values(g.id,n,left(trim(coalesce(p_house,'')),40));
  else update kk_people set name=n,house=left(trim(coalesce(p_house,'')),40) where id=p_id and group_id=g.id; end if; end $$;
-- Add many people at once. p_list is [{"name":"Ana","house":"Cruz"}, ...]
create or replace function public.kk_people_add(p_admin uuid, p_code text, p_list jsonb) returns json language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); x jsonb; nm text; n int; added int := 0; skip text[] := '{}'; begin
  perform 1 from kk_groups where id=g.id for update;
  if (select drawn from kk_groups where id=g.id) then raise exception 'Names are already drawn. Undo the draw first.'; end if;
  if jsonb_typeof(p_list) is distinct from 'array' or jsonb_array_length(p_list)=0 then raise exception 'Type at least one name.'; end if;
  select count(*) into n from kk_people where group_id=g.id;
  for x in select * from jsonb_array_elements(p_list) loop
    nm := left(regexp_replace(trim(coalesce(x->>'name','')),'\s+',' ','g'),40);
    if nm='' then continue; end if;
    if exists(select 1 from kk_people where group_id=g.id and lower(name)=lower(nm)) then skip := skip||nm; continue; end if;
    if n+added>=60 then raise exception 'That goes over the limit of 60 people. Nothing was added.'; end if;
    insert into kk_people(group_id,name,house) values(g.id,nm,left(trim(coalesce(x->>'house','')),40)); added := added+1;
  end loop;
  return json_build_object('added',added,'skipped',to_json(skip)); end $$;
create or replace function public.kk_person_del(p_admin uuid, p_code text, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  if g.drawn then raise exception 'Names are already drawn. Undo the draw first.'; end if;
  delete from kk_people where id=p_id and group_id=g.id; end $$;
create or replace function public.kk_pin_reset(p_admin uuid, p_code text, p_id uuid) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  update kk_people set pin_hash=null,fails=0,locked_until=null where id=p_id and group_id=g.id;
  delete from kk_sessions where person_id=p_id and group_id=g.id; end $$;
create or replace function public.kk_undraw(p_admin uuid, p_code text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  delete from kk_notes where giver_id in(select id from kk_people where group_id=g.id);
  update kk_people set baby_id=null,opened=false,gift='none' where group_id=g.id;
  update kk_groups set drawn=false,revealed=false where id=g.id; end $$;

create or replace function public.kk_draw(p_admin uuid, p_code text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); ids uuid[]; h text[]; b int[]; n int; i int; j int; t int; tries int := 0; big record; bad int[]; before int; after int;
begin
  perform 1 from kk_groups where id=g.id for update;
  if (select drawn from kk_groups where id=g.id) then raise exception 'Names are already drawn.'; end if;
  -- a blank household means "can draw anyone", so each blank counts as its own household
  select array_agg(id order by id), array_agg(coalesce(nullif(lower(house),''),id::text) order by id), count(*) into ids,h,n from kk_people where group_id=g.id;
  if n<3 then raise exception 'Add at least 3 people before drawing.'; end if;
  select max(house) as house, count(*) as c into big from kk_people where group_id=g.id and house<>'' group by lower(house) order by 2 desc limit 1;
  if big.c*2>n then raise exception 'More than half the people are in %, so there is no fair draw. Split them up or leave some blank.',big.house; end if;
  select array_agg(x order by random()) into b from generate_series(1,n) x;
  loop
    select array_agg(x) into bad from generate_series(1,n) x where h[x]=h[b[x]];
    exit when bad is null;
    tries := tries+1; if tries>20000 then raise exception 'The draw did not finish. Please tap Draw again.'; end if;
    i := bad[1+floor(random()*array_length(bad,1))::int]; j := 1+floor(random()*n)::int;
    before := (h[i]=h[b[i]])::int+(h[j]=h[b[j]])::int; after := (h[i]=h[b[j]])::int+(h[j]=h[b[i]])::int;
    if after<=before then t:=b[i]; b[i]:=b[j]; b[j]:=t; end if;
  end loop;
  delete from kk_notes where giver_id=any(ids);
  for i in 1..n loop update kk_people set baby_id=ids[b[i]],opened=false,gift='none' where id=ids[i]; end loop;
  update kk_groups set drawn=true,revealed=false where id=g.id; end $$;
create or replace function public.kk_slug_save(p_admin uuid, p_code text, p_slug text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); v text := trim(coalesce(p_slug,'')); begin
  if v='' then update kk_groups set slug=null where id=g.id; return; end if;
  if v !~ '^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$' then raise exception 'Use only letters, numbers and dashes.'; end if;
  if length(v)<4 or length(v)>30 then raise exception 'Use 4 to 30 characters.'; end if;
  if lower(v) ~ '^[0-9a-f]{12}$' or lower(v) in('index','config','invite','admin','organizer','join','home','login','help','about','privacy','terms','netlify') or exists(select 1 from kk_groups where lower(slug)=lower(v) and id<>g.id) then raise exception 'That link is taken. Try another one.'; end if;
  update kk_groups set slug=v where id=g.id;
exception when unique_violation then raise exception 'That link is taken. Try another one.'; end $$;
create or replace function public.kk_self_join(p_admin uuid, p_code text, p_on boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin update kk_groups set self_join=p_on where id=g.id; end $$;
create or replace function public.kk_reveal(p_admin uuid, p_code text, p_on boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  if not g.drawn then raise exception 'Names have not been drawn yet.'; end if;
  update kk_groups set revealed=p_on where id=g.id; end $$;

-- One trip instead of two: do one action, then hand back the refreshed page data.
create or replace function public.kk_act(p_do text, p_args jsonb, p_code text, p_token uuid default null, p_admin uuid default null) returns json language plpgsql security definer set search_path=public,extensions as $$
declare a jsonb := coalesce(p_args,'{}'); r json; i uuid := nullif(a->>'p_id','')::uuid; begin
  case p_do
    when 'vote' then perform kk_vote(p_token,i);
    when 'gift' then perform kk_gift(p_token,a->>'p_gift');
    when 'note' then perform kk_note(p_token,(a->>'p_to_baby')::boolean,a->>'p_body');
    when 'open' then r := kk_open(p_token);
    when 'me_save' then perform kk_me_save(p_token,a->>'p_likes',a->>'p_sizes',a->>'p_avoid');
    when 'wish_save' then perform kk_wish_save(p_token,i,a->>'p_title',a->>'p_link',a->>'p_note',(a->>'p_top')::boolean);
    when 'face_save' then perform kk_face_save(p_code,p_token,p_admin,i,a->>'p_pic');
    when 'wish_del' then perform kk_wish_del(p_token,i);
    when 'theme_add' then perform kk_theme_add(p_code,(a->>'p_token')::uuid,(a->>'p_admin')::uuid,a->>'p_title');
    when 'theme_del' then perform kk_theme_del(p_admin,p_code,i);
    when 'theme_pick' then perform kk_theme_pick(p_admin,p_code,i);
    when 'voting' then perform kk_voting(p_admin,p_code,(a->>'p_on')::boolean);
    when 'slug_save' then perform kk_slug_save(p_admin,p_code,a->>'p_slug');
    when 'self_join' then perform kk_self_join(p_admin,p_code,(a->>'p_on')::boolean);
    when 'group_save' then perform kk_group_save(p_admin,p_code,a->>'p_title',nullif(a->>'p_date','')::date,a->>'p_time',a->>'p_place',a->>'p_budget',a->>'p_theme',a->>'p_note');
    when 'person_save' then perform kk_person_save(p_admin,p_code,i,a->>'p_name',a->>'p_house');
    when 'people_add' then r := kk_people_add(p_admin,p_code,a->'p_list');
    when 'person_del' then perform kk_person_del(p_admin,p_code,i);
    when 'pin_reset' then perform kk_pin_reset(p_admin,p_code,i);
    when 'draw' then perform kk_draw(p_admin,p_code);
    when 'undraw' then perform kk_undraw(p_admin,p_code);
    when 'reveal' then perform kk_reveal(p_admin,p_code,(a->>'p_on')::boolean);
    else raise exception 'Unknown action.';
  end case;
  return json_build_object('result',r,'state',kk_state(p_code,p_token,p_admin)); end $$;

-- Helpers (kk__) stay private. The site may only call the kk_ functions.
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname ~ '^kk_' loop
    execute 'revoke execute on function '||f.sig||' from public, anon, authenticated';
    if f.proname !~ '^kk__' then execute 'grant execute on function '||f.sig||' to anon, authenticated'; end if; end loop; end $$;
notify pgrst, 'reload schema';
