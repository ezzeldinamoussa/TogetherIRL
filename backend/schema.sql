-- ─────────────────────────────────────────────────────────────
-- TogetherIRL Database Schema
--
-- Run this once in a new Supabase project: Dashboard → SQL Editor.
-- It is safe to re-run: every statement is "if not exists" or
-- "create or replace".
--
-- Rebuilt in December 2026 from the live database's table definitions,
-- plus the backend code for the constraints those definitions don't
-- show. The previous version covered 6 of the 12 tables, and several
-- of those 6 had since changed shape.
--
-- Access model: the Flutter app never queries these tables. Every read
-- and write goes through the Dart backend, which uses the service-role
-- key and therefore bypasses Row Level Security. RLS is enabled on every
-- table, and the public anon key (which ships inside the app) can read
-- nothing directly. The one exception is two read-only policies a signed-in
-- user needs for Realtime: their own invites, and the memberships of groups
-- they are in (see ACCESS CONTROL).
-- ─────────────────────────────────────────────────────────────


-- ══ USERS ═════════════════════════════════════════════════════

-- ── profiles ──────────────────────────────────────────────────
-- One row per user, created automatically on sign-up (trigger below).
create table if not exists profiles (
  id                      uuid primary key references auth.users(id) on delete cascade,
  display_name            text,
  avatar_url              text,
  bio                     text,
  dietary_restrictions    text[]  default '{}',
  max_travel_distance_km  integer default 10,
  -- Legacy home location, from before profile_locations existed.
  -- Still read as a fallback when a user has no saved 'home' row.
  zipcode                 text,
  home_lat                double precision,
  home_lng                double precision,
  updated_at              timestamptz default now()
);

create or replace function handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, display_name, avatar_url)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email, '@', 1)),
    new.raw_user_meta_data->>'avatar_url'
  );
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure handle_new_user();


-- ── profile_locations ─────────────────────────────────────────
-- Saved starting points, entered as ZIP codes and geocoded on save.
create table if not exists profile_locations (
  user_id     uuid references auth.users(id) on delete cascade,
  label       text not null check (label in ('home', 'school', 'work')),
  zipcode     text not null,
  lat         double precision not null,
  lng         double precision not null,
  updated_at  timestamptz not null default now(),
  primary key (user_id, label)
);


-- ══ GROUPS ════════════════════════════════════════════════════

create table if not exists groups (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  description text,
  emoji       text default '🎉',
  created_by  uuid references auth.users(id) on delete set null,
  created_at  timestamptz default now()
);

create table if not exists group_members (
  group_id   uuid references groups(id) on delete cascade,
  user_id    uuid references auth.users(id) on delete cascade,
  role       text not null default 'member' check (role in ('admin', 'member')),
  status     text not null default 'active' check (status in ('active', 'left', 'removed')),
  joined_at  timestamptz default now(),
  primary key (group_id, user_id)
);

create table if not exists group_invites (
  id               uuid primary key default gen_random_uuid(),
  group_id         uuid references groups(id) on delete cascade,
  invited_user_id  uuid references auth.users(id) on delete cascade,
  invited_by       uuid references auth.users(id) on delete set null,
  status           text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
  expires_at       timestamptz not null,
  created_at       timestamptz default now()
);


-- ══ PLANNER AND ITINERARIES ═══════════════════════════════════

create table if not exists hangout_plans (
  id                uuid primary key default gen_random_uuid(),
  group_id          uuid references groups(id) on delete cascade,
  created_by        uuid references auth.users(id) on delete set null,
  title             text not null default 'Hangout',
  status            text not null default 'collecting_preferences'
                      check (status in ('collecting_preferences', 'planning', 'confirmed', 'completed')),
  -- Separate from status: tracks the AI generator. The backend claims a
  -- hangout by flipping idle/failed → generating in one conditional
  -- update, so two members submitting at once cannot start two runs.
  itinerary_status  text not null default 'idle'
                      check (itinerary_status in ('idle', 'generating', 'ready', 'failed')),
  planned_for       timestamptz,
  created_at        timestamptz default now(),
  updated_at        timestamptz default now()
);

-- One row per member per hangout; resubmitting upserts over it.
create table if not exists hangout_preferences (
  hangout_plan_id         uuid references hangout_plans(id) on delete cascade,
  user_id                 uuid references auth.users(id) on delete cascade,
  budget_range            integer,          -- dollars per person
  activity_types          text[] default '{}',
  food_preferences        text[] default '{}',
  max_travel_distance_km  integer,
  notes                   text,
  -- Where this member starts from for this hangout, resolved to
  -- coordinates by the backend when the form is submitted.
  location_source         text check (location_source in ('home', 'school', 'work', 'current', 'manual')),
  location_zip            text,
  location_lat            double precision,
  location_lng            double precision,
  updated_at              timestamptz default now(),
  primary key (hangout_plan_id, user_id)
);

-- Each generation run inserts a new row; the app reads the newest.
create table if not exists hangout_itineraries (
  id                   uuid primary key default gen_random_uuid(),
  hangout_plan_id      uuid not null references hangout_plans(id) on delete cascade,
  plans                jsonb,               -- the three validated plans
  summary              text,                -- mirrors plan 1, for older clients
  stops                jsonb,               -- mirrors plan 1, for older clients
  selected_plan_index  integer,
  selected_by          uuid references auth.users(id) on delete set null,
  selected_at          timestamptz,
  generated_at         timestamptz not null default now()
);


-- ══ BILLS ═════════════════════════════════════════════════════

create table if not exists hangout_bills (
  id           uuid primary key default gen_random_uuid(),
  group_id     uuid references groups(id) on delete cascade,
  created_by   uuid references auth.users(id) on delete set null,
  title        text not null default 'Bill',
  tip_percent  integer not null default 18,
  created_at   timestamptz default now()
);

create table if not exists bill_items (
  id       uuid primary key default gen_random_uuid(),
  bill_id  uuid references hangout_bills(id) on delete cascade,
  name     text not null,
  price    numeric not null
);

-- Who shares each item. An item with several rows is split equally.
create table if not exists bill_assignments (
  bill_item_id  uuid references bill_items(id) on delete cascade,
  user_id       uuid references auth.users(id) on delete cascade,
  primary key (bill_item_id, user_id)
);


-- ══ MEMORIES ══════════════════════════════════════════════════

create table if not exists hangout_photo_sessions (
  id               uuid primary key default gen_random_uuid(),
  group_id         uuid references groups(id) on delete cascade,
  hangout_plan_id  uuid references hangout_plans(id) on delete set null,
  title            text not null default 'Photo Collection',
  opens_at         timestamptz default now(),
  closes_at        timestamptz default (now() + interval '24 hours'),
  created_at       timestamptz default now()
);

-- One row per member who has responded. photo_urls holds storage
-- paths, not links: the backend signs them on every read, and only for
-- photos the viewer may see (see the reveal rule in photos.dart).
create table if not exists hangout_member_photos (
  id           uuid primary key default gen_random_uuid(),
  session_id   uuid references hangout_photo_sessions(id) on delete cascade,
  user_id      uuid references auth.users(id) on delete cascade,
  status       text not null default 'pending' check (status in ('pending', 'uploaded', 'skipped')),
  photo_urls   text[] default '{}',
  uploaded_at  timestamptz,
  unique (session_id, user_id)              -- upsert target for upload/skip
);


-- ══ VIEWS ═════════════════════════════════════════════════════

-- Who has and hasn't submitted preferences for each hangout.
create or replace view hangout_response_status as
select
  gm.group_id,
  hp.id as hangout_plan_id,
  gm.user_id,
  p.display_name,
  p.avatar_url,
  (pref.user_id is not null) as has_submitted
from hangout_plans hp
join group_members gm on gm.group_id = hp.group_id and gm.status = 'active'
join profiles p on p.id = gm.user_id
left join hangout_preferences pref
  on pref.hangout_plan_id = hp.id and pref.user_id = gm.user_id;

-- Everything the itinerary generator needs about each member, with the
-- starting point resolved: the hangout-specific choice if there is one,
-- otherwise the legacy home location on the profile.
create or replace view hangout_member_constraints as
select
  pref.hangout_plan_id,
  pref.user_id,
  p.display_name,
  p.zipcode,
  p.home_lat,
  p.home_lng,
  pref.budget_range,
  pref.activity_types,
  pref.food_preferences,
  pref.notes,
  coalesce(pref.max_travel_distance_km, p.max_travel_distance_km) as max_travel_distance_km,
  array_cat(pref.food_preferences, coalesce(p.dietary_restrictions, '{}')) as all_dietary_constraints,
  pref.location_source,
  pref.location_zip,
  pref.location_lat,
  pref.location_lng,
  coalesce(pref.location_lat, p.home_lat) as resolved_lat,
  coalesce(pref.location_lng, p.home_lng) as resolved_lng
from hangout_preferences pref
join profiles p on p.id = pref.user_id;


-- ══ ACCESS CONTROL ════════════════════════════════════════════

alter table profiles                enable row level security;
alter table profile_locations       enable row level security;
alter table groups                  enable row level security;
alter table group_members           enable row level security;
alter table group_invites           enable row level security;
alter table hangout_plans           enable row level security;
alter table hangout_preferences     enable row level security;
alter table hangout_itineraries     enable row level security;
alter table hangout_bills           enable row level security;
alter table bill_items              enable row level security;
alter table bill_assignments        enable row level security;
alter table hangout_photo_sessions  enable row level security;
alter table hangout_member_photos   enable row level security;

-- Views run with their owner's rights, so RLS on the tables underneath
-- does not protect them. hangout_member_constraints exposes every
-- member's coordinates; nothing but the backend may read either view.
revoke all on hangout_response_status    from anon, authenticated;
revoke all on hangout_member_constraints from anon, authenticated;

-- Realtime only delivers a change to a user who may read the row, so
-- without these the Home screen's live updates never arrive. Read-only,
-- and limited to what the app already shows that user.

-- A policy on group_members cannot query group_members itself (Postgres
-- would recurse), so membership is checked in a security-definer function.
create or replace function is_active_member(gid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from group_members
    where group_id = gid and user_id = auth.uid() and status = 'active'
  );
$$;

drop policy if exists "read own invites" on group_invites;
create policy "read own invites" on group_invites
  for select to authenticated
  using (invited_user_id = auth.uid());

drop policy if exists "read memberships of own groups" on group_members;
create policy "read memberships of own groups" on group_members
  for select to authenticated
  using (user_id = auth.uid() or is_active_member(group_id));


-- ══ STORAGE ═══════════════════════════════════════════════════

-- Private: photos are only reachable through short-lived signed links.
insert into storage.buckets (id, name, public)
values ('hangout-photos', 'hangout-photos', false)
on conflict (id) do update set public = false;


-- ══ REALTIME ══════════════════════════════════════════════════

-- GroupProvider and InviteProvider subscribe to changes on these two
-- tables to refresh the Home screen without polling.
do $$
declare t text;
begin
  foreach t in array array['group_members', 'group_invites'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;


-- ══ INDEXES ═══════════════════════════════════════════════════

create index if not exists idx_group_members_user      on group_members(user_id);
create index if not exists idx_group_members_group     on group_members(group_id);
create index if not exists idx_group_invites_user      on group_invites(invited_user_id);
create index if not exists idx_hangout_plans_group     on hangout_plans(group_id);
create index if not exists idx_hangout_prefs_plan      on hangout_preferences(hangout_plan_id);
create index if not exists idx_itineraries_plan        on hangout_itineraries(hangout_plan_id, generated_at desc);
create index if not exists idx_bills_group             on hangout_bills(group_id);
create index if not exists idx_bill_items_bill         on bill_items(bill_id);
create index if not exists idx_photo_sessions_group    on hangout_photo_sessions(group_id, closes_at);
