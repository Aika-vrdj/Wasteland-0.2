-- rebelwasteland TEST database setup, exported 2026-12-02 02:14:07.110356+00
-- structure + item list only; no player data, no redeem codes
set check_function_bodies = off;

create type public.collectible_rarity as enum ('common', 'uncommon', 'rare', 'legendary');

create table public.collectibles (
  id text not null,
  name text not null,
  description text not null,
  image_url text not null,
  rarity collectible_rarity not null,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  type text not null,
  is_active boolean default true,
  redeem_code text
);

create table public.player_inventory (
  id uuid default gen_random_uuid() not null,
  player_id uuid not null,
  collectible_id text not null,
  quantity integer default 1 not null,
  acquired_at timestamp with time zone default now(),
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now()
);

create table public.players (
  id uuid not null,
  rebel_points integer default 100 not null,
  level integer default 1 not null,
  xp integer default 0 not null,
  last_sign_in timestamp with time zone,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  username text,
  auth_user_id uuid,
  kick_id text,
  discord_id text,
  discord_username text,
  kick_username text,
  is_resistance_fighter boolean default false,
  is_rebel_insider boolean default false
);

create table public.redeem_code_uses (
  id uuid default gen_random_uuid() not null,
  code text not null,
  player_id uuid not null,
  redeemed_at timestamp with time zone default now()
);

create table public.redeem_codes (
  code text not null,
  reward_amount integer not null,
  max_uses integer,
  uses_count integer default 0 not null,
  expires_at timestamp with time zone,
  active boolean default true not null,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now()
);

alter table public.collectibles add constraint collectibles_pkey PRIMARY KEY (id);

alter table public.player_inventory add constraint player_inventory_pkey PRIMARY KEY (id);

alter table public.players add constraint players_pkey PRIMARY KEY (id);

alter table public.redeem_code_uses add constraint redeem_code_uses_code_player_id_key UNIQUE (code, player_id);

alter table public.redeem_code_uses add constraint redeem_code_uses_pkey PRIMARY KEY (id);

alter table public.redeem_codes add constraint redeem_codes_max_uses_check CHECK ((max_uses > 0));

alter table public.redeem_codes add constraint redeem_codes_pkey PRIMARY KEY (code);

alter table public.redeem_codes add constraint redeem_codes_reward_amount_check CHECK ((reward_amount > 0));

alter table public.player_inventory add constraint fk_player_inventory_collectible FOREIGN KEY (collectible_id) REFERENCES collectibles(id) ON DELETE CASCADE;

alter table public.player_inventory add constraint player_inventory_player_id_fkey FOREIGN KEY (player_id) REFERENCES players(id);

alter table public.players add constraint players_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id);

alter table public.redeem_code_uses add constraint redeem_code_uses_code_fkey FOREIGN KEY (code) REFERENCES redeem_codes(code);

alter table public.redeem_code_uses add constraint redeem_code_uses_player_id_fkey FOREIGN KEY (player_id) REFERENCES players(id);

CREATE INDEX idx_collectibles_rarity ON public.collectibles USING btree (rarity);

CREATE INDEX idx_player_inventory_collectible_id ON public.player_inventory USING btree (collectible_id);

CREATE INDEX idx_player_inventory_player_id ON public.player_inventory USING btree (player_id);

CREATE UNIQUE INDEX players_discord_id_key ON public.players USING btree (discord_id) WHERE (discord_id IS NOT NULL);

CREATE UNIQUE INDEX players_kick_id_key ON public.players USING btree (kick_id) WHERE (kick_id IS NOT NULL);

CREATE UNIQUE INDEX players_username_lower_unique ON public.players USING btree (lower(username)) WHERE (username IS NOT NULL);

CREATE OR REPLACE FUNCTION public.add_rebel_points_batch(p_usernames text[], p_points integer)
 RETURNS TABLE(kick_username text, rebel_points integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  PERFORM set_config('rebel.trusted_write', 'on', true);

  RETURN QUERY
  UPDATE players p
  SET rebel_points = coalesce(p.rebel_points, 0) + p_points
  FROM (
    SELECT lower(unnest(p_usernames)) AS target_user
  ) u
  WHERE lower(p.kick_username) = u.target_user
  RETURNING p.kick_username, p.rebel_points;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.add_rebel_points_by_kick(p_kick_username text, p_points integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  updated_balance int;
BEGIN
  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET rebel_points = coalesce(rebel_points, 0) + p_points
  WHERE lower(kick_username) = lower(p_kick_username)
  RETURNING rebel_points INTO updated_balance;

  RETURN updated_balance; -- NULL if no player has this kick_username linked
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_redeem_code(p_collectible_id text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_owned integer;
  v_code text;
  v_type text;
BEGIN
  IF v_uid IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT quantity INTO v_owned
  FROM player_inventory
  WHERE player_id = v_uid AND collectible_id = p_collectible_id;

  IF v_owned IS NULL OR v_owned < 1 THEN
    RETURN json_build_object('success', false, 'error', 'You do not own this item');
  END IF;

  SELECT redeem_code, type INTO v_code, v_type
  FROM collectibles
  WHERE id = p_collectible_id;

  IF v_type IS DISTINCT FROM 'cupon' OR v_code IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'This item has no redeemable code');
  END IF;

  RETURN json_build_object('success', true, 'code', v_code);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  INSERT INTO public.players (id, rebel_points, level, xp, last_sign_in)
  VALUES (new.id, 100, 1, 0, NULL)
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.handle_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.link_kick_identity(p_id uuid, p_kick_id text, p_kick_username text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET kick_id = p_kick_id,
      kick_username = p_kick_username
  WHERE id = p_id;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Player not found');
  END IF;

  RETURN json_build_object('success', true, 'kick_id', p_kick_id, 'kick_username', p_kick_username);
EXCEPTION
  WHEN unique_violation THEN
    RETURN json_build_object('success', false, 'error', 'That Kick account is already linked to a different player');
END;
$function$
;

CREATE OR REPLACE FUNCTION public.perform_gacha_roll()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  p_id uuid := auth.uid();
  roll_cost CONSTANT integer := 10;
  current_rp integer;
  current_xp integer;
  current_level integer;
  rand double precision;
  chosen_rarity collectible_rarity;
  chosen_item collectibles%ROWTYPE;
  xp_gained integer;
  new_xp integer;
  new_level integer;
  xp_needed integer;
  existing_qty integer;
BEGIN
  IF p_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT rebel_points, xp, level
  INTO current_rp, current_xp, current_level
  FROM players
  WHERE id = p_id
  FOR UPDATE;

  IF current_rp IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Player not found');
  END IF;

  IF current_rp < roll_cost THEN
    RETURN json_build_object('success', false, 'error', 'Not enough Rebel Points');
  END IF;

  rand := random();
  IF rand < 0.03 THEN
    chosen_rarity := 'legendary';
  ELSIF rand < 0.10 THEN
    chosen_rarity := 'rare';
  ELSIF rand < 0.25 THEN
    chosen_rarity := 'uncommon';
  ELSE
    chosen_rarity := 'common';
  END IF;

  SELECT * INTO chosen_item
  FROM collectibles
  WHERE rarity = chosen_rarity AND is_active = true
  ORDER BY random()
  LIMIT 1;

  IF chosen_item.id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'No collectibles available for that rarity right now');
  END IF;

  xp_gained := CASE chosen_rarity
    WHEN 'legendary' THEN 20
    WHEN 'rare' THEN 10
    WHEN 'uncommon' THEN 5
    ELSE 1
  END;

  new_xp := current_xp + xp_gained;
  new_level := current_level;
  LOOP
    xp_needed := new_level * 100;
    EXIT WHEN new_xp < xp_needed;
    new_xp := new_xp - xp_needed;
    new_level := new_level + 1;
  END LOOP;

  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET rebel_points = current_rp - roll_cost,
      xp = new_xp,
      level = new_level
  WHERE id = p_id;

  SELECT quantity INTO existing_qty
  FROM player_inventory
  WHERE player_id = p_id AND collectible_id = chosen_item.id;

  IF existing_qty IS NOT NULL THEN
    UPDATE player_inventory
    SET quantity = existing_qty + 1
    WHERE player_id = p_id AND collectible_id = chosen_item.id;
  ELSE
    INSERT INTO player_inventory (player_id, collectible_id, quantity)
    VALUES (p_id, chosen_item.id, 1);
  END IF;

  RETURN json_build_object(
    'success', true,
    'item', json_build_object(
      'id', chosen_item.id,
      'name', chosen_item.name,
      'description', chosen_item.description,
      'image_url', chosen_item.image_url,
      'rarity', chosen_item.rarity,
      'type', chosen_item.type
    ),
    'xp_gained', xp_gained,
    'new_rebel_points', current_rp - roll_cost,
    'new_level', new_level,
    'new_xp', new_xp
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.protect_player_economy()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  IF (NEW.rebel_points IS DISTINCT FROM OLD.rebel_points
      OR NEW.xp IS DISTINCT FROM OLD.xp
      OR NEW.level IS DISTINCT FROM OLD.level
      OR NEW.discord_id IS DISTINCT FROM OLD.discord_id
      OR NEW.discord_username IS DISTINCT FROM OLD.discord_username
      OR NEW.kick_id IS DISTINCT FROM OLD.kick_id
      OR NEW.kick_username IS DISTINCT FROM OLD.kick_username)
     AND coalesce(current_setting('rebel.trusted_write', true), '') <> 'on' THEN
    RAISE EXCEPTION 'rebel_points, xp, level, and linked-account fields can only be changed by trusted server functions';
  END IF;
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.redeem_code(code_to_redeem text, player uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_player uuid := auth.uid();
  code_record redeem_codes%ROWTYPE;
BEGIN
  IF v_player IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT * FROM redeem_codes
  WHERE code = code_to_redeem
  AND active = true
  AND (expires_at IS NULL OR expires_at > now())
  FOR UPDATE
  INTO code_record;

  IF code_record.code IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Invalid or expired code');
  END IF;

  IF code_record.max_uses IS NOT NULL AND code_record.uses_count >= code_record.max_uses THEN
    RETURN json_build_object('success', false, 'error', 'Code has reached maximum uses');
  END IF;

  IF EXISTS (
    SELECT 1 FROM redeem_code_uses
    WHERE code = code_to_redeem AND player_id = v_player
  ) THEN
    RETURN json_build_object('success', false, 'error', 'You have already used this code');
  END IF;

  INSERT INTO redeem_code_uses (code, player_id)
  VALUES (code_to_redeem, v_player);

  UPDATE redeem_codes
  SET uses_count = uses_count + 1,
      active = CASE
        WHEN max_uses IS NOT NULL AND uses_count + 1 >= max_uses THEN false
        ELSE active
      END
  WHERE code = code_to_redeem;

  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET rebel_points = rebel_points + code_record.reward_amount
  WHERE id = v_player;

  RETURN json_build_object(
    'success', true,
    'reward_amount', code_record.reward_amount
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.sell_all_duplicates(p_collectible_id text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  inv_record player_inventory%ROWTYPE;
  item_rarity collectible_rarity;
  unit_price integer;
  units_to_sell integer;
  total_rp integer;
  current_rp integer;
BEGIN
  IF v_uid IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT * INTO inv_record
  FROM player_inventory
  WHERE player_id = v_uid AND collectible_id = p_collectible_id
  FOR UPDATE;

  IF inv_record.id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Item not found in inventory');
  END IF;

  IF inv_record.quantity <= 1 THEN
    RETURN json_build_object('success', false, 'error', 'No duplicates to sell');
  END IF;

  SELECT rarity INTO item_rarity FROM collectibles WHERE id = p_collectible_id;

  unit_price := CASE item_rarity
    WHEN 'legendary' THEN 100
    WHEN 'rare' THEN 50
    WHEN 'uncommon' THEN 10
    ELSE 5
  END;

  units_to_sell := inv_record.quantity - 1;
  total_rp := units_to_sell * unit_price;

  UPDATE player_inventory SET quantity = 1 WHERE id = inv_record.id;

  PERFORM set_config('rebel.trusted_write', 'on', true);
  SELECT rebel_points INTO current_rp FROM players WHERE id = v_uid FOR UPDATE;
  UPDATE players SET rebel_points = current_rp + total_rp WHERE id = v_uid;

  RETURN json_build_object(
    'success', true,
    'units_sold', units_to_sell,
    'rp_gained', total_rp,
    'new_rebel_points', current_rp + total_rp
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.sell_collectible(p_collectible_id text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  p_id uuid := auth.uid();
  inv_record player_inventory%ROWTYPE;
  item_rarity collectible_rarity;
  rp_gain integer;
  current_rp integer;
BEGIN
  IF p_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT * INTO inv_record
  FROM player_inventory
  WHERE player_id = p_id AND collectible_id = p_collectible_id
  FOR UPDATE;

  IF inv_record.id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Item not found in inventory');
  END IF;

  SELECT rarity INTO item_rarity FROM collectibles WHERE id = p_collectible_id;

  rp_gain := CASE item_rarity
    WHEN 'legendary' THEN 100
    WHEN 'rare' THEN 50
    WHEN 'uncommon' THEN 10
    ELSE 5
  END;

  IF inv_record.quantity <= 1 THEN
    DELETE FROM player_inventory WHERE id = inv_record.id;
  ELSE
    UPDATE player_inventory SET quantity = quantity - 1 WHERE id = inv_record.id;
  END IF;

  PERFORM set_config('rebel.trusted_write', 'on', true);

  SELECT rebel_points INTO current_rp FROM players WHERE id = p_id FOR UPDATE;
  UPDATE players SET rebel_points = current_rp + rp_gain WHERE id = p_id;

  RETURN json_build_object(
    'success', true,
    'rp_gained', rp_gain,
    'new_rebel_points', current_rp + rp_gain,
    'remaining_quantity', GREATEST(inv_record.quantity - 1, 0)
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.sync_discord_identity()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_discord_id text;
  v_discord_username text;
BEGIN
  IF v_uid IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT
    coalesce(identity_data->>'provider_id', identity_data->>'sub'),
    coalesce(identity_data->>'global_name', identity_data->>'full_name', identity_data->>'name', identity_data->>'preferred_username')
  INTO v_discord_id, v_discord_username
  FROM auth.identities
  WHERE user_id = v_uid AND provider = 'discord'
  ORDER BY created_at DESC
  LIMIT 1;

  IF v_discord_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'No linked Discord identity found');
  END IF;

  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET discord_id = v_discord_id,
      discord_username = v_discord_username
  WHERE id = v_uid;

  RETURN json_build_object('success', true, 'discord_id', v_discord_id, 'discord_username', v_discord_username);
EXCEPTION
  WHEN unique_violation THEN
    RETURN json_build_object('success', false, 'error', 'That Discord account is already linked to a different player');
END;
$function$
;

CREATE OR REPLACE FUNCTION public.update_player_stats(p_id uuid, rp_change integer, xp_gained integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  current_rp integer;
  current_xp integer;
  current_level integer;
  new_xp integer;
  new_level integer;
  xp_needed integer;
BEGIN
  -- Get current stats
  SELECT rebel_points, xp, level
  INTO current_rp, current_xp, current_level
  FROM players
  WHERE id = p_id
  FOR UPDATE;

  -- Calculate new values
  current_rp := current_rp + rp_change;
  new_xp := current_xp + xp_gained;
  new_level := current_level;
  
  -- Calculate level ups
  LOOP
    xp_needed := new_level * 100;
    EXIT WHEN new_xp < xp_needed;
    new_xp := new_xp - xp_needed;
    new_level := new_level + 1;
  END LOOP;

  -- Update player record
  UPDATE players
  SET rebel_points = current_rp,
      xp = new_xp,
      level = new_level
  WHERE id = p_id;
END;
$function$
;

create or replace view public.player_leaderboard as
 WITH owned AS (
         SELECT pi.player_id,
            count(DISTINCT pi.collectible_id) AS total_items,
            count(DISTINCT
                CASE
                    WHEN c.type = 'food'::text AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS food_owned,
            count(DISTINCT
                CASE
                    WHEN c.type = 'gear'::text AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS gear_owned,
            count(DISTINCT
                CASE
                    WHEN c.type = 'useless'::text AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS useless_owned,
            count(DISTINCT
                CASE
                    WHEN c.rarity = 'common'::collectible_rarity AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS common_owned,
            count(DISTINCT
                CASE
                    WHEN c.rarity = 'uncommon'::collectible_rarity AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS uncommon_owned,
            count(DISTINCT
                CASE
                    WHEN c.rarity = 'rare'::collectible_rarity AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS rare_owned,
            count(DISTINCT
                CASE
                    WHEN c.rarity = 'legendary'::collectible_rarity AND c.is_active THEN pi.collectible_id
                    ELSE NULL::text
                END) AS legendary_owned
           FROM player_inventory pi
             JOIN collectibles c ON c.id = pi.collectible_id
          GROUP BY pi.player_id
        ), totals AS (
         SELECT count(*) FILTER (WHERE collectibles.type = 'food'::text AND collectibles.is_active) AS food_total,
            count(*) FILTER (WHERE collectibles.type = 'gear'::text AND collectibles.is_active) AS gear_total,
            count(*) FILTER (WHERE collectibles.type = 'useless'::text AND collectibles.is_active) AS useless_total,
            count(*) FILTER (WHERE collectibles.rarity = 'common'::collectible_rarity AND collectibles.is_active) AS common_total,
            count(*) FILTER (WHERE collectibles.rarity = 'uncommon'::collectible_rarity AND collectibles.is_active) AS uncommon_total,
            count(*) FILTER (WHERE collectibles.rarity = 'rare'::collectible_rarity AND collectibles.is_active) AS rare_total,
            count(*) FILTER (WHERE collectibles.rarity = 'legendary'::collectible_rarity AND collectibles.is_active) AS legendary_total
           FROM collectibles
        )
 SELECT p.id AS player_id,
    COALESCE(p.username, 'unnamed scavenger'::text) AS username,
    p.level,
    p.xp,
    COALESCE(o.total_items, 0::bigint) AS total_items,
    COALESCE(o.food_owned, 0::bigint) >= t.food_total AND t.food_total > 0 AS medal_food,
    COALESCE(o.gear_owned, 0::bigint) >= t.gear_total AND t.gear_total > 0 AS medal_gear,
    COALESCE(o.useless_owned, 0::bigint) >= t.useless_total AND t.useless_total > 0 AS medal_useless,
    COALESCE(o.common_owned, 0::bigint) >= t.common_total AND t.common_total > 0 AS medal_common,
    COALESCE(o.uncommon_owned, 0::bigint) >= t.uncommon_total AND t.uncommon_total > 0 AS medal_uncommon,
    COALESCE(o.rare_owned, 0::bigint) >= t.rare_total AND t.rare_total > 0 AS medal_rare,
    COALESCE(o.legendary_owned, 0::bigint) >= t.legendary_total AND t.legendary_total > 0 AS medal_legendary
   FROM players p
     LEFT JOIN owned o ON o.player_id = p.id
     CROSS JOIN totals t
  ORDER BY p.level DESC, p.xp DESC;

-- (trigger function not copied) CREATE TRIGGER don_guard_member_flags BEFORE INSERT OR UPDATE ON public.players FOR EACH ROW EXECUTE FUNCTION don_guard_member_flags();

CREATE TRIGGER enforce_player_economy BEFORE UPDATE ON public.players FOR EACH ROW EXECUTE FUNCTION protect_player_economy();

CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION handle_new_user();

CREATE TRIGGER set_collectibles_updated_at BEFORE UPDATE ON public.collectibles FOR EACH ROW EXECUTE FUNCTION handle_updated_at();

CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.player_inventory FOR EACH ROW EXECUTE FUNCTION handle_updated_at();

CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.players FOR EACH ROW EXECUTE FUNCTION handle_updated_at();

alter table public.collectibles enable row level security;

alter table public.player_inventory enable row level security;

alter table public.players enable row level security;

alter table public.redeem_code_uses enable row level security;

alter table public.redeem_codes enable row level security;

create policy "Anyone can read active codes" on public.redeem_codes as PERMISSIVE for SELECT to public using (((active = true) AND ((expires_at IS NULL) OR (expires_at > now()))));

create policy "Anyone can read collectibles" on public.collectibles as PERMISSIVE for SELECT to public using (true);

create policy "Public read access to player_inventory" on public.player_inventory as PERMISSIVE for SELECT to public using (true);

create policy "Users can insert their own redemptions" on public.redeem_code_uses as PERMISSIVE for INSERT to authenticated with check ((player_id = ( SELECT auth.uid() AS uid)));

create policy "Users can read own inventory" on public.player_inventory as PERMISSIVE for SELECT to authenticated using ((player_id = ( SELECT auth.uid() AS uid)));

create policy "Users can read own player data" on public.players as PERMISSIVE for SELECT to authenticated using ((id = ( SELECT auth.uid() AS uid)));

create policy "Users can read their own redemptions" on public.redeem_code_uses as PERMISSIVE for SELECT to authenticated using ((player_id = ( SELECT auth.uid() AS uid)));

create policy "Users can update their own profile" on public.players as PERMISSIVE for UPDATE to authenticated using ((auth.uid() = id));

create policy "players owner insert" on public.players as PERMISSIVE for INSERT to authenticated with check ((id = auth.uid()));

create policy "players owner update" on public.players as PERMISSIVE for UPDATE to authenticated using ((id = auth.uid())) with check ((id = auth.uid()));

revoke all on public.collectibles from anon, authenticated;

revoke all on public.player_inventory from anon, authenticated;

revoke all on public.player_leaderboard from anon, authenticated;

revoke all on public.players from anon, authenticated;

revoke all on public.redeem_code_uses from anon, authenticated;

revoke all on public.redeem_codes from anon, authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.collectibles to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.collectibles to authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.player_inventory to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.player_inventory to authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.player_leaderboard to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.player_leaderboard to authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.players to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.players to authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.redeem_code_uses to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.redeem_code_uses to authenticated;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.redeem_codes to anon;

grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on public.redeem_codes to authenticated;

revoke all on function public.add_rebel_points_batch(p_usernames text[], p_points integer) from public, anon, authenticated;

revoke all on function public.add_rebel_points_by_kick(p_kick_username text, p_points integer) from public, anon, authenticated;

revoke all on function public.get_redeem_code(p_collectible_id text) from public, anon, authenticated;

revoke all on function public.handle_new_user() from public, anon, authenticated;

revoke all on function public.handle_updated_at() from public, anon, authenticated;

revoke all on function public.link_kick_identity(p_id uuid, p_kick_id text, p_kick_username text) from public, anon, authenticated;

revoke all on function public.perform_gacha_roll() from public, anon, authenticated;

revoke all on function public.protect_player_economy() from public, anon, authenticated;

revoke all on function public.redeem_code(code_to_redeem text, player uuid) from public, anon, authenticated;

revoke all on function public.sell_all_duplicates(p_collectible_id text) from public, anon, authenticated;

revoke all on function public.sell_collectible(p_collectible_id text) from public, anon, authenticated;

revoke all on function public.sync_discord_identity() from public, anon, authenticated;

revoke all on function public.update_player_stats(p_id uuid, rp_change integer, xp_gained integer) from public, anon, authenticated;

grant execute on function public.get_redeem_code(p_collectible_id text) to authenticated;

grant execute on function public.get_redeem_code(p_collectible_id text) to public;

grant execute on function public.handle_new_user() to anon;

grant execute on function public.handle_new_user() to authenticated;

grant execute on function public.handle_new_user() to public;

grant execute on function public.handle_updated_at() to anon;

grant execute on function public.handle_updated_at() to authenticated;

grant execute on function public.handle_updated_at() to public;

grant execute on function public.perform_gacha_roll() to authenticated;

grant execute on function public.perform_gacha_roll() to public;

grant execute on function public.protect_player_economy() to anon;

grant execute on function public.protect_player_economy() to authenticated;

grant execute on function public.protect_player_economy() to public;

grant execute on function public.redeem_code(code_to_redeem text, player uuid) to anon;

grant execute on function public.redeem_code(code_to_redeem text, player uuid) to authenticated;

grant execute on function public.redeem_code(code_to_redeem text, player uuid) to public;

grant execute on function public.sell_all_duplicates(p_collectible_id text) to authenticated;

grant execute on function public.sell_all_duplicates(p_collectible_id text) to public;

grant execute on function public.sell_collectible(p_collectible_id text) to authenticated;

grant execute on function public.sell_collectible(p_collectible_id text) to public;

grant execute on function public.sync_discord_identity() to anon;

grant execute on function public.sync_discord_identity() to authenticated;

grant execute on function public.sync_discord_identity() to public;

insert into public.collectibles select * from jsonb_populate_recordset(null::public.collectibles, E'[{"id": "l4", "name": "Advanced Nutrient Dispenser", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l4.png\\n", "is_active": true, "created_at": "2025-01-12T14:35:58.423196+00:00", "updated_at": "2025-01-19T22:09:09.323028+00:00", "description": "All meals. Zero enjoyment."}, {"id": "l3", "name": "Synthetic Steak", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l3.png", "is_active": true, "created_at": "2025-01-12T14:34:41.186396+00:00", "updated_at": "2025-01-19T22:07:46.068865+00:00", "description": "Meat, minus the animal part."}, {"id": "c11", "name": "Worn-Out Backpack", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c11.png\\n", "is_active": true, "created_at": "2025-01-12T02:16:15.340288+00:00", "updated_at": "2025-01-21T18:40:41.705059+00:00", "description": "Holds dreams… and not much."}, {"id": "c12", "name": "Rusty Screwdriver", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c12.png\\n", "is_active": true, "created_at": "2025-01-12T02:16:38.646227+00:00", "updated_at": "2025-01-21T18:40:43.273162+00:00", "description": "Only works on very soft screws."}, {"id": "c13", "name": "Tattered Hoodie", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c13.png\\n", "is_active": true, "created_at": "2025-01-12T02:17:12.274537+00:00", "updated_at": "2025-01-21T18:40:44.678326+00:00", "description": "Fashionably post-apocalyptic chic."}, {"id": "c14", "name": "Roll of Duct Tape", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c14.png\\n", "is_active": true, "created_at": "2025-01-12T02:18:37.803736+00:00", "updated_at": "2025-01-21T18:40:46.005412+00:00", "description": "Rebellion, now in adhesive form."}, {"id": "c15", "name": "Cheap Flashlight ", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c15.png\\n", "is_active": true, "created_at": "2025-01-12T02:19:23.328909+00:00", "updated_at": "2025-01-21T18:40:47.438797+00:00", "description": " Now you see me… maybe."}, {"id": "c4", "name": "Ramen Cup", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c4.png\\n", "is_active": true, "created_at": "2025-01-12T02:11:06.659218+00:00", "updated_at": "2025-01-21T18:40:51.393794+00:00", "description": " Just add water! Oh, right…"}, {"id": "c5", "name": "Water Purification Tablets", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c5.png\\n", "is_active": true, "created_at": "2025-01-12T02:11:48.40918+00:00", "updated_at": "2025-01-21T18:40:57.465733+00:00", "description": "Turns poison into less poison."}, {"id": "c6", "name": "Broken Lava Lamp", "type": "useless", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c6.png\\n", "is_active": true, "created_at": "2025-01-12T02:12:18.603379+00:00", "updated_at": "2025-01-21T18:40:58.988155+00:00", "description": "Mood lighting for the apocalypse."}, {"id": "c2", "name": "Half-Eaten Protein Bar", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c2.png\\n", "is_active": true, "created_at": "2025-01-12T02:01:46.273818+00:00", "updated_at": "2025-01-21T18:40:58.571374+00:00", "description": "Whose teeth marks are these?"}, {"id": "c7", "name": "Rusty Nail Clippers", "type": "useless", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c7.png\\n", "is_active": true, "created_at": "2025-01-12T02:12:58.452173+00:00", "updated_at": "2025-01-21T18:41:01.037067+00:00", "description": "For rebels who manicure too."}, {"id": "c8", "name": "Empty Soda Can", "type": "useless", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c8.png\\n", "is_active": true, "created_at": "2025-01-12T02:13:23.485173+00:00", "updated_at": "2025-01-21T18:41:02.494807+00:00", "description": "Future grenade or musical instrument?"}, {"id": "c9", "name": "Cracked Mirror", "type": "useless", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c9.png\\n", "is_active": true, "created_at": "2025-01-12T02:14:10.211611+00:00", "updated_at": "2025-01-21T18:41:05.542001+00:00", "description": "Seven years of bad luck."}, {"id": "l1", "name": "Ration Pack for 7 Days", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l1.png\\n\\n", "is_active": true, "created_at": "2025-01-12T14:33:14.136647+00:00", "updated_at": "2025-01-21T18:41:06.91645+00:00", "description": "Luxury meals for one rebel."}, {"id": "r7", "name": "Neon Sign Fragment", "type": "useless", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r7.png\\n", "is_active": true, "created_at": "2025-01-12T14:16:02.206209+00:00", "updated_at": "2025-01-21T18:40:11.09813+00:00", "description": "\\"Rebel Lives!\\", literal shattered hopes and dreams."}, {"id": "u9", "name": "Empty Medicine Injector", "type": "useless", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u9.png\\n", "is_active": true, "created_at": "2025-01-12T02:26:33.024681+00:00", "updated_at": "2025-01-21T18:40:02.170049+00:00", "description": "Hope, minus the actual medicine."}, {"id": "u8", "name": "Bag of Loose Wires", "type": "useless", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u8.png\\n", "is_active": true, "created_at": "2025-01-12T02:25:36.582156+00:00", "updated_at": "2025-01-21T18:40:00.226902+00:00", "description": "DIY projects or trip hazards?"}, {"id": "u7", "name": "Holographic Postcard", "type": "useless", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u7.png\\n", "is_active": true, "created_at": "2025-01-12T02:24:36.910287+00:00", "updated_at": "2025-01-21T18:39:58.445602+00:00", "description": "Wish you weren’t here."}, {"id": "u6", "name": "Antique Pocket Watch", "type": "useless", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u6.png\\n", "is_active": true, "created_at": "2025-01-12T02:24:02.417799+00:00", "updated_at": "2025-01-21T18:39:57.029458+00:00", "description": "Counts down to zero. Always."}, {"id": "u5", "name": "Box of Protein Cubes", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u5.png\\n", "is_active": true, "created_at": "2025-01-12T02:23:29.963123+00:00", "updated_at": "2025-01-21T18:39:54.595948+00:00", "description": "Mystery meat, now cubed!"}, {"id": "u4", "name": "Energy Drink Can", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u4.png\\n", "is_active": true, "created_at": "2025-01-12T02:22:58.047347+00:00", "updated_at": "2025-01-21T18:39:52.949277+00:00", "description": "Heart palpitations in a can."}, {"id": "u3", "name": "Tin of Instant Coffee", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u3.png\\n", "is_active": true, "created_at": "2025-01-12T02:22:25.494804+00:00", "updated_at": "2025-01-21T18:39:49.210639+00:00", "description": "Hope in bean-flavored powder."}, {"id": "u2", "name": "Canned Vegetables", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u2.png\\n", "is_active": true, "created_at": "2025-01-12T02:21:43.178794+00:00", "updated_at": "2025-01-21T18:39:47.70135+00:00", "description": "Vegetables in sauce—or sauce?"}, {"id": "u15", "name": "Improvised Smoke Bomb", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u15.png\\n", "is_active": true, "created_at": "2025-01-12T02:32:57.701469+00:00", "updated_at": "2025-01-21T18:39:45.580959+00:00", "description": "Poof! Gone! Except the smell."}, {"id": "u14", "name": "Hackable Keycard", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u14.png\\n", "is_active": true, "created_at": "2025-01-12T02:32:23.615109+00:00", "updated_at": "2025-01-21T18:39:43.886512+00:00", "description": "Access denied. Try harder."}, {"id": "u13", "name": "Cheap Night-Vision Goggles", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u13.png\\n", "is_active": true, "created_at": "2025-01-12T02:31:02.743815+00:00", "updated_at": "2025-01-21T18:39:42.337318+00:00", "description": "See danger… kinda close up."}, {"id": "u12", "name": "Kevlar Glove (Single)", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u12.png\\n", "is_active": true, "created_at": "2025-01-12T02:30:16.068629+00:00", "updated_at": "2025-01-21T18:39:40.977394+00:00", "description": "The other hand is jealous."}, {"id": "u10", "name": "Broken Synccom", "type": "useless", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u10.png\\n", "is_active": true, "created_at": "2025-01-12T02:28:12.474594+00:00", "updated_at": "2025-01-21T18:39:37.677777+00:00", "description": "Angry birds? More like angry you."}, {"id": "r6", "name": "Prototype AI Chip", "type": "useless", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r6.png", "is_active": true, "created_at": "2025-01-12T14:15:10.479864+00:00", "updated_at": "2025-01-21T18:40:12.57851+00:00", "description": "Smarter than you, probably."}, {"id": "r2", "name": "Pack of Freeze-Dried Fruit", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r2.png", "is_active": true, "created_at": "2025-01-12T02:37:16.782322+00:00", "updated_at": "2025-01-21T18:40:18.540167+00:00", "description": "Fruit’s evil twin: crunchy."}, {"id": "r1", "name": "Self-Heating Meal Kit", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r1.png\\n", "is_active": true, "created_at": "2025-01-12T02:36:47.280976+00:00", "updated_at": "2025-01-21T18:40:29.593739+00:00", "description": "Hot meals, hotter disappointment."}, {"id": "c10", "name": "Burnt Out Glowstick", "type": "useless", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c10.png\\n\\n", "is_active": true, "created_at": "2025-01-12T02:15:04.323087+00:00", "updated_at": "2025-01-21T18:40:40.264599+00:00", "description": "Rave''s over, go home."}, {"id": "u1", "name": "Pack of Jerky", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u1.png\\n\\n", "is_active": true, "created_at": "2025-01-12T02:20:11.328157+00:00", "updated_at": "2025-01-21T18:39:36.05806+00:00", "description": "Probably not made from rat."}, {"id": "l5", "name": "Flask with Vintage Whisky", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l5.png\\n", "is_active": true, "created_at": "2025-01-12T14:36:47.471542+00:00", "updated_at": "2025-01-19T22:09:18.800039+00:00", "description": "Drinks like rebellion, burns worse."}, {"id": "l6", "name": "AI-Powered Companion Cube", "type": "useless", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l6.png\\n", "is_active": true, "created_at": "2025-01-12T14:37:21.732266+00:00", "updated_at": "2025-01-19T22:10:07.777541+00:00", "description": "Friend, foe, or paperweight?"}, {"id": "l7", "name": "Pre-War Relic", "type": "useless", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l7.png\\n", "is_active": true, "created_at": "2025-01-12T14:38:34.063034+00:00", "updated_at": "2025-01-19T22:10:16.405698+00:00", "description": "Useless, but still a piece of history."}, {"id": "l8", "name": "Hologram Recording", "type": "useless", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l8.png\\n\\n", "is_active": true, "created_at": "2025-01-12T14:39:09.863442+00:00", "updated_at": "2025-01-19T22:10:25.608567+00:00", "description": "Motivational speech, with glitches."}, {"id": "l9", "name": "VR Helmet", "type": "useless", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l9.png\\n", "is_active": true, "created_at": "2025-01-12T14:39:46.840065+00:00", "updated_at": "2025-01-19T22:10:36.245868+00:00", "description": "Immersive headaches, guaranteed."}, {"id": "l2", "name": "Bottled Water", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l2.png\\n", "is_active": true, "created_at": "2025-01-12T14:33:56.257804+00:00", "updated_at": "2025-01-19T22:07:54.472499+00:00", "description": "Enough to bathe! Just kidding."}, {"id": "l15", "name": "Drone Companion", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l15.png", "is_active": true, "created_at": "2025-01-12T14:49:10.81141+00:00", "updated_at": "2025-01-19T22:08:02.45072+00:00", "description": "A best friend with WiFi."}, {"id": "l11", "name": "Functional Stealth Suit", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l11.png", "is_active": true, "created_at": "2025-01-12T14:41:12.66322+00:00", "updated_at": "2025-01-21T18:41:09.749101+00:00", "description": "Blend in, until you trip."}, {"id": "l12", "name": "Hacking Tablet", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l12.png", "is_active": true, "created_at": "2025-01-12T14:45:53.240461+00:00", "updated_at": "2025-01-21T18:41:11.801581+00:00", "description": "The iPad of rebellion."}, {"id": "l13", "name": "Plasma Cutter", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l13.png", "is_active": true, "created_at": "2025-01-12T14:47:08.983555+00:00", "updated_at": "2025-01-21T18:41:13.151312+00:00", "description": "Cuts steel, or sandwiches."}, {"id": "l14", "name": "Advanced Med-Kit", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l14.png", "is_active": true, "created_at": "2025-01-12T14:48:28.491105+00:00", "updated_at": "2025-01-21T18:41:14.935247+00:00", "description": "Heals wounds, not broken dreams."}, {"id": "r5", "name": "Nutritional Gel", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r5.png", "is_active": true, "created_at": "2025-01-12T14:14:10.290102+00:00", "updated_at": "2025-01-21T18:40:14.001192+00:00", "description": "Dessert, dinner, and nightmares."}, {"id": "r4", "name": "Jar of Synthetic Honey", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r4.png", "is_active": true, "created_at": "2025-01-12T02:39:07.824048+00:00", "updated_at": "2025-01-21T18:40:15.461494+00:00", "description": "Tastes like bees but techier."}, {"id": "r3", "name": "Bottle of Clean Water", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r3.png", "is_active": true, "created_at": "2025-01-12T02:38:40.913637+00:00", "updated_at": "2025-01-21T18:40:16.900068+00:00", "description": "Priceless liquid gold, no bubbles."}, {"id": "r14", "name": "Hacking Device", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r14.png", "is_active": true, "created_at": "2025-01-12T14:31:22.086338+00:00", "updated_at": "2025-01-21T18:40:19.775714+00:00", "description": "Hack the planet! Starting small."}, {"id": "r13", "name": "Bulletproof Vest", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r13.png", "is_active": true, "created_at": "2025-01-12T14:23:01.677857+00:00", "updated_at": "2025-01-21T18:40:22.625947+00:00", "description": "Stops bullets… eventually."}, {"id": "r15", "name": "High-Powered Flashlight", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r15.png", "is_active": true, "created_at": "2025-01-12T14:32:16.687727+00:00", "updated_at": "2025-01-21T18:40:21.148076+00:00", "description": "Sunbeam in a post-apocalypse."}, {"id": "r12", "name": "EMP Grenade", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r12.png", "is_active": true, "created_at": "2025-01-12T14:22:28.965358+00:00", "updated_at": "2025-01-21T18:40:25.352416+00:00", "description": "Takes out bots—and your phone."}, {"id": "r11", "name": "Portable Holo-Projector (low batery)", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r11.png\\n", "is_active": true, "created_at": "2025-01-12T14:20:33.947345+00:00", "updated_at": "2025-01-21T18:40:26.7556+00:00", "description": "For moments you’ll immediately lose."}, {"id": "r10", "name": "Cracked VR Goggles", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r10.png\\n", "is_active": true, "created_at": "2025-01-12T14:19:42.277858+00:00", "updated_at": "2025-01-21T18:40:28.262524+00:00", "description": "Experience nausea in 3D."}, {"id": "l10", "name": "Rare Rebel Dog Tag", "type": "useless", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l10.png", "is_active": true, "created_at": "2025-01-12T14:40:25.086181+00:00", "updated_at": "2025-01-21T18:41:08.359959+00:00", "description": "Proof heroes die, too."}, {"id": "r9", "name": "Data Disk, corrupted", "type": "useless", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r9.png", "is_active": true, "created_at": "2025-01-12T14:18:23.942962+00:00", "updated_at": "2025-01-21T18:40:07.957438+00:00", "description": "Can’t read it; can’t toss."}, {"id": "u11", "name": "Multi-Tool with Missing Parts", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u11.png\\n", "is_active": true, "created_at": "2025-01-12T02:28:40.942253+00:00", "updated_at": "2025-01-21T18:39:39.476839+00:00", "description": "Swiss Army knife’s broke cousin."}, {"id": "r8", "name": "Vintage Music Player", "type": "useless", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r8.png", "is_active": true, "created_at": "2025-01-12T14:17:27.392363+00:00", "updated_at": "2025-01-21T18:40:09.542005+00:00", "description": " (with 1 song), let’s hope it’s not Nickelback."}, {"id": "c1", "name": "Can of Tuna", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c1.png\\n", "is_active": true, "created_at": "2025-01-12T02:00:07.255041+00:00", "updated_at": "2025-01-21T18:40:38.737176+00:00", "description": "Tastes like rebellion… and regret."}, {"id": "c3", "name": "Bag of Stale Chips", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c3.png\\n", "is_active": true, "created_at": "2025-01-12T02:10:40.14234+00:00", "updated_at": "2025-01-21T18:40:50.087267+00:00", "description": "Crunchy or just really loud?"}, {"id": "p1", "name": "Imagination", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p1.png\\n\\n", "is_active": true, "created_at": "2025-01-19T22:17:59.671221+00:00", "updated_at": "2026-09-05T22:03:10.140058+00:00", "description": "music download"}, {"id": "p10", "name": "Keys", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p10.png\\n", "is_active": true, "created_at": "2025-01-19T22:24:27.7898+00:00", "updated_at": "2026-09-05T22:03:33.594623+00:00", "description": "music download"}, {"id": "p11", "name": "Play", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p11.png\\n", "is_active": true, "created_at": "2025-01-19T22:24:55.538708+00:00", "updated_at": "2026-09-05T22:03:54.547042+00:00", "description": "music download"}, {"id": "p12", "name": "Edgerunners", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p12.png\\n", "is_active": true, "created_at": "2025-01-19T22:25:24.368936+00:00", "updated_at": "2026-09-05T22:04:16.855191+00:00", "description": "music download"}, {"id": "p16", "name": "Synthbeat Trilogy", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p16.png\\n", "is_active": true, "created_at": "2025-01-19T22:27:36.525088+00:00", "updated_at": "2026-09-05T22:04:39.860651+00:00", "description": "PDF book download"}, {"id": "p2", "name": "Genesis EP", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p2.png\\n", "is_active": true, "created_at": "2025-01-19T22:18:40.313612+00:00", "updated_at": "2026-09-05T22:06:31.703421+00:00", "description": "music download"}, {"id": "p8", "name": "LOFI", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p8.png\\n", "is_active": true, "created_at": "2025-01-19T22:22:20.204335+00:00", "updated_at": "2026-09-05T22:08:20.920994+00:00", "description": "music download"}, {"id": "p9", "name": "Love Song in Binary", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p9.png\\n", "is_active": true, "created_at": "2025-01-19T22:23:18.719301+00:00", "updated_at": "2026-09-05T22:08:50.913527+00:00", "description": "music download"}, {"id": "p7", "name": "Journey", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p7.png\\n", "is_active": true, "created_at": "2025-01-19T22:21:40.429937+00:00", "updated_at": "2026-09-05T22:09:10.609002+00:00", "description": "music download"}, {"id": "p6", "name": "Singularity", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p6.png\\n", "is_active": true, "created_at": "2025-01-19T22:21:08.06308+00:00", "updated_at": "2026-09-05T22:09:27.406029+00:00", "description": "music download"}, {"id": "p5", "name": "Outsider", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p5.png\\n", "is_active": true, "created_at": "2025-01-19T22:20:24.977279+00:00", "updated_at": "2026-09-05T22:10:02.529914+00:00", "description": "music download"}, {"id": "p4", "name": "Shanti", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p4.png\\n", "is_active": true, "created_at": "2025-01-19T22:19:48.0254+00:00", "updated_at": "2026-09-05T22:10:20.025678+00:00", "description": "music download"}, {"id": "p3", "name": "Synthbeat Rebellion", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p3.png\\n", "is_active": true, "created_at": "2025-01-19T22:19:14.880894+00:00", "updated_at": "2026-09-05T22:10:48.20381+00:00", "description": "music download"}, {"id": "r16", "name": "pizza slice", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r16.png\\n", "is_active": true, "created_at": "2025-08-14T21:28:00.91581+00:00", "updated_at": "2025-08-14T21:28:00.91581+00:00", "description": "May cause uncontrollable rebellion"}, {"id": "l16", "name": "Bad Pizza", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l16.png", "is_active": true, "created_at": "2025-08-14T21:55:10.350717+00:00", "updated_at": "2025-08-14T21:55:10.350717+00:00", "description": "Not approved by anyone."}, {"id": "r17", "name": "Neon Instant Ramen", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r17.png", "is_active": true, "created_at": "2025-11-18T23:09:50.382156+00:00", "updated_at": "2025-11-18T23:09:50.382156+00:00", "description": "Glows in the dark. Soon, your insides will too."}, {"id": "u17", "name": "Bug Protein Bar", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u17.png", "is_active": true, "created_at": "2025-11-18T23:10:36.441743+00:00", "updated_at": "2025-11-18T23:10:36.441743+00:00", "description": "100% natural, 0% edible. Way too crunchy."}, {"id": "c17", "name": "Canned ''Pure'' Water", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c17.png", "is_active": true, "created_at": "2025-11-18T23:12:52.815005+00:00", "updated_at": "2025-11-18T23:12:52.815005+00:00", "description": "Tastes like rust, heavy metals, and broken corporate promises."}, {"id": "u18", "name": "''Overload'' Energy Drink", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u18.png", "is_active": true, "created_at": "2025-11-18T23:13:26.758745+00:00", "updated_at": "2025-11-18T23:13:26.758745+00:00", "description": "Gives you wings, or cardiac arrest. 50/50 chance."}, {"id": "u16", "name": "Mystery Meat Skewer", "type": "food", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u16.png", "is_active": true, "created_at": "2025-11-18T23:14:35.035249+00:00", "updated_at": "2025-11-18T23:14:35.035249+00:00", "description": "Rat? Synthetic? Don''t ask, just swallow."}, {"id": "c19", "name": "Military Grade Powdered Coffee", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c19.png", "is_active": true, "created_at": "2025-11-18T23:15:11.063827+00:00", "updated_at": "2025-11-18T23:15:11.063827+00:00", "description": "Tastes like gunpowder and hate. Slaps you awake."}, {"id": "r18", "name": "Dehydrated Pizza", "type": "food", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r18.png", "is_active": true, "created_at": "2025-11-18T23:15:42.999091+00:00", "updated_at": "2025-11-18T23:15:42.999091+00:00", "description": "Cardboard texture, flavor of sad nostalgia."}, {"id": "c18", "name": "Canned Peaches", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c18.png", "is_active": true, "created_at": "2025-11-18T23:16:38.026417+00:00", "updated_at": "2025-11-18T23:16:38.026417+00:00", "description": "The ultimate luxury. Probably worth more than your life."}, {"id": "c16", "name": "Generic Soylent Green", "type": "food", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c16.png", "is_active": true, "created_at": "2025-11-18T23:17:11.489408+00:00", "updated_at": "2025-11-18T23:17:11.489408+00:00", "description": "Now with more ''people'' than ever."}, {"id": "l17", "name": "Infinite Nicotine Gum", "type": "food", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l17.png", "is_active": true, "created_at": "2025-11-18T23:17:41.114768+00:00", "updated_at": "2025-11-18T23:17:41.114768+00:00", "description": "The flavor is gone, but it stops the hand tremors."}, {"id": "u19", "name": "One-Eyed Surveillance Drone", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u19.png", "is_active": true, "created_at": "2025-11-20T14:01:03.977223+00:00", "updated_at": "2025-11-20T14:01:03.977223+00:00", "description": "Flies in circles and records in 144p. Better than nothing."}, {"id": "c23", "name": "Rusty Machete", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c23.png", "is_active": true, "created_at": "2025-11-20T14:01:45.051006+00:00", "updated_at": "2025-11-20T14:01:45.051006+00:00", "description": "Physical Dmg +5, Tetanus Dmg +50."}, {"id": "u21", "name": "Glitchy Mag-Boots", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u21.png", "is_active": true, "created_at": "2025-11-20T14:02:30.956382+00:00", "updated_at": "2025-11-20T14:02:30.956382+00:00", "description": "Sticks to metal surfaces... usually at the worst possible time."}, {"id": "l18", "name": "Invisibility Cloak", "type": "gear", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/legendary/l18.png", "is_active": true, "created_at": "2025-11-20T14:03:12.458058+00:00", "updated_at": "2025-11-20T14:03:12.458058+00:00", "description": "Makes you unseen, but the battery lasts 4 seconds."}, {"id": "c22", "name": "DIY Signal Jammer", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c22.png", "is_active": true, "created_at": "2025-11-20T14:03:47.720864+00:00", "updated_at": "2025-11-20T14:03:47.720864+00:00", "description": "Blocks the cops, and unfortunately, your music playlist."}, {"id": "r19", "name": "Second-Hand Mech Arm", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r19.png", "is_active": true, "created_at": "2025-11-20T14:04:25.163992+00:00", "updated_at": "2025-11-20T14:04:25.163992+00:00", "description": "Has a will of its own. Loves making obscene gestures."}, {"id": "r20", "name": "Improved Night Vision Goggles", "type": "gear", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/rare/r20.png\\n", "is_active": true, "created_at": "2025-11-20T14:05:15.415427+00:00", "updated_at": "2025-11-20T14:05:15.415427+00:00", "description": "Everything looks green, sometimes you see things that aren''t there."}, {"id": "u20", "name": "''Lightweight'' Kevlar Vest", "type": "gear", "rarity": "uncommon", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/uncommon/u20.png", "is_active": true, "created_at": "2025-11-20T14:06:09.524643+00:00", "updated_at": "2025-11-20T14:06:09.524643+00:00", "description": "So light it''s basically a t-shirt with high hopes."}, {"id": "c21", "name": "Hacked Auto-Pick", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c21.png", "is_active": true, "created_at": "2025-11-20T14:06:45.4596+00:00", "updated_at": "2025-11-20T14:06:45.4596+00:00", "description": "Opens 60% of doors. The other 40% trigger the alarm."}, {"id": "c20", "name": "Clogged Filter Mask", "type": "gear", "rarity": "common", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/common/c20.png", "is_active": true, "created_at": "2025-11-20T14:07:22.270998+00:00", "updated_at": "2025-11-20T14:07:22.270998+00:00", "description": "Filters radiation, smells like gym socks."}, {"id": "p23", "name": "K.I.D.", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/P23.png", "is_active": true, "created_at": "2025-11-18T22:01:00.456301+00:00", "updated_at": "2026-09-05T22:07:09.399426+00:00", "description": "music download"}, {"id": "s2", "name": "Explosive Christmas", "type": "limited", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/special/granade.png", "is_active": false, "created_at": "2025-12-03T16:22:31.007794+00:00", "updated_at": "2026-01-07T17:53:58.975621+00:00", "description": "Guaranteed to warm up the room. Once."}, {"id": "s1", "name": "Robot Heart ", "type": "limited", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/special/valentines.png?t=2025-01-21T18%3A31%3A56.359Z", "is_active": false, "created_at": "2025-01-21T18:33:20.879397+00:00", "updated_at": "2026-02-28T21:07:04.015142+00:00", "description": "At least its not broken"}, {"id": "s3", "name": "Wings of Glory", "type": "limited", "rarity": "rare", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4n3mOofBovJ890doE7i5bc2wG3qAeMuVyLNXnO", "is_active": false, "created_at": "2026-04-30T22:18:38.437292+00:00", "updated_at": "2026-07-18T18:02:05.829061+00:00", "description": "These once-glorious wings are now mostly a tetanus hazard."}, {"id": "s4", "name": "Daft Punk Helmet", "type": "limited", "rarity": "uncommon", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4nmUc0CERk2MatBrVc01ibwYAJfnEOKUITCoDe", "is_active": false, "created_at": "2026-05-23T23:04:57.398861+00:00", "updated_at": "2026-07-18T18:02:15.704461+00:00", "description": "Legend says this helmet once changed music forever"}, {"id": "s5", "name": "Aika''s helmet?", "type": "limited", "rarity": "rare", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4nhvQ0lkOfETuP07Soqyd6iRGZj3Ywr4aALK2V", "is_active": false, "created_at": "2026-07-18T18:01:44.027184+00:00", "updated_at": "2026-07-28T03:46:54.032558+00:00", "description": "Forged for war. Retired to the DJ booth."}, {"id": "p17", "name": "Take my Hand", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p17.png", "is_active": true, "created_at": "2025-02-01T02:44:40.91444+00:00", "updated_at": "2026-09-05T22:04:56.708828+00:00", "description": "music download"}, {"id": "p18", "name": "Beat the System", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p18.png", "is_active": true, "created_at": "2025-02-19T22:51:51.234079+00:00", "updated_at": "2026-09-05T22:05:46.386593+00:00", "description": "PFD Book Download"}, {"id": "p19", "name": "Anarchy", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p19.png", "is_active": true, "created_at": "2025-11-18T21:58:37.72828+00:00", "updated_at": "2026-09-05T22:06:09.232018+00:00", "description": "music download"}, {"id": "p22", "name": "Obey", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/P22.png", "is_active": true, "created_at": "2025-11-18T22:00:22.120333+00:00", "updated_at": "2026-09-05T22:06:51.328053+00:00", "description": "music download"}, {"id": "p25", "name": "Come Get Us", "type": "cupon", "rarity": "legendary", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4nyYvHcXP58vSm9iERFsMwbgP46tN31D0pJOaW\\n", "is_active": true, "created_at": "2026-08-27T20:57:27.744866+00:00", "updated_at": "2026-09-06T04:35:48.77282+00:00", "description": "music download"}, {"id": "p24", "name": "Keys II", "type": "cupon", "rarity": "legendary", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4nBX1UvBbLqlzab9V3O8TDQumfd5UjgEv1oRw0\\n", "is_active": true, "created_at": "2026-08-27T20:56:46.206862+00:00", "updated_at": "2026-09-05T22:53:50.596996+00:00", "description": "Digital download"}, {"id": "s6", "name": "Contraband Cupcake", "type": "limited", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/special/cupcake.png", "is_active": false, "created_at": "2026-09-07T23:01:50.645689+00:00", "updated_at": "2026-10-27T17:49:41.942508+00:00", "description": "Another year survived. Somehow."}, {"id": "p26", "name": "Rebel Personalities", "type": "cupon", "rarity": "legendary", "image_url": "https://d8nvki5qdn.ufs.sh/f/dJ06NnVVPu4nHG8ee0kd6gP1pL2OmSEdy7KvnxQsqk0l59cM", "is_active": true, "created_at": "2026-09-05T22:25:36.63472+00:00", "updated_at": "2026-09-11T20:40:17.564317+00:00", "description": "PDF Book Download"}, {"id": "s7", "name": "Doom''s Day Chip", "type": "limited", "rarity": "rare", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/special/doomsday.png", "is_active": true, "created_at": "2026-10-27T17:46:16.694893+00:00", "updated_at": "2026-10-27T17:46:41.84363+00:00", "description": "Trick or treat? Neither. This chip just wants to watch the world crash."}, {"id": "p27", "name": "Aika5", "type": "cupon", "rarity": "legendary", "image_url": "https://twyfuamtvdbtbnvbalbe.supabase.co/storage/v1/object/public/collectible-images/cupons/p24.png", "is_active": true, "created_at": "2026-11-13T18:30:47.740157+00:00", "updated_at": "2026-11-30T18:48:23.646916+00:00", "description": "music download"}]');