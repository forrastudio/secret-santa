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
alter table public.kk_themes enable row level security;
alter table public.kk_votes enable row level security;
revoke all on public.kk_groups, public.kk_people, public.kk_wishes, public.kk_notes, public.kk_sessions, public.kk_hosts, public.kk_themes, public.kk_votes from anon, authenticated;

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

create or replace function public.kk_host_new(p_name text, p_pass text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare h uuid; t uuid; n text := kk__name(p_name); begin
  if (select count(*) from kk_hosts where created_at>now()-interval '1 hour')>=20 then raise exception 'Too many new organizers right now. Try again in an hour.'; end if;
  if length(coalesce(p_pass,''))<8 then raise exception 'Use at least 8 characters for the password.'; end if;
  if exists(select 1 from kk_hosts where lower(name)=lower(n)) then raise exception 'That organizer name is taken. Sign in, or pick another name.'; end if;
  insert into kk_hosts(name,pass_hash) values(n,crypt(p_pass,gen_salt('bf'))) returning id into h;
  insert into kk_sessions(host_id) values(h) returning token into t;
  return json_build_object('token',t); end $$;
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
  return json_build_object('name',h.name,'groups',(select coalesce(json_agg(json_build_object('code',g.code,'title',g.title,'date',g.party_date,'place',g.place,'theme',g.theme,'voting',g.voting,'drawn',g.drawn,'revealed',g.revealed,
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
  if g.id is null then return json_build_object('error','This exchange was not found. Check the link.'); end if;
  select p.* into m from kk_sessions s join kk_people p on p.id=s.person_id where s.token=p_token and s.group_id=g.id;
  a := exists(select 1 from kk_sessions where token=p_admin and host_id=g.host_id);
  return json_build_object(
    'group',json_build_object('title',g.title,'date',g.party_date,'time',g.party_time,'place',g.place,'budget',g.budget,'theme',g.theme,'voting',g.voting,'self_join',g.self_join,'note',g.note,'drawn',g.drawn,'revealed',g.revealed),
    'people',(select coalesce(json_agg(json_build_object('id',p.id,'name',p.name,'joined',p.pin_hash is not null,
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
create or replace function public.kk_self_join(p_admin uuid, p_code text, p_on boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin update kk_groups set self_join=p_on where id=g.id; end $$;
create or replace function public.kk_reveal(p_admin uuid, p_code text, p_on boolean) returns void language plpgsql security definer set search_path=public,extensions as $$
declare g kk_groups := kk__adm(p_admin,p_code); begin
  if not g.drawn then raise exception 'Names have not been drawn yet.'; end if;
  update kk_groups set revealed=p_on where id=g.id; end $$;

-- Helpers (kk__) stay private. The site may only call the kk_ functions.
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname ~ '^kk_' loop
    execute 'revoke execute on function '||f.sig||' from public, anon, authenticated';
    if f.proname !~ '^kk__' then execute 'grant execute on function '||f.sig||' to anon, authenticated'; end if; end loop; end $$;
notify pgrst, 'reload schema';
