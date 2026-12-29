-- Security round 4: coins that came free can't become creator money.

-- Coins someone paid for (and hasn't spent) are the only coins that can be
-- tipped. Free coins (games, streaks, karma, gifts back) can still buy skins
-- and boosts, but tips turn into creator earnings that may one day be paid
-- out, so farming free coins must not lead there.
ALTER TABLE users ADD COLUMN tippable_coins INT NOT NULL DEFAULT 0 CHECK (tippable_coins >= 0);

-- Whatever lowers the balance lowers the tippable part with it.
CREATE FUNCTION clamp_tippable() RETURNS trigger AS $$
BEGIN
  IF NEW.tippable_coins > NEW.coins THEN
    NEW.tippable_coins := GREATEST(NEW.coins, 0);
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER users_clamp_tippable BEFORE INSERT OR UPDATE OF coins, tippable_coins ON users
  FOR EACH ROW EXECUTE FUNCTION clamp_tippable();

-- Tips wait out Google Play's refund window before they could ever be paid
-- out, and a refund of coins that were already tipped marks those tips.
ALTER TABLE tips ADD COLUMN hold_until TIMESTAMPTZ NOT NULL DEFAULT now() + interval '120 days';
ALTER TABLE tips ADD COLUMN disputed BOOLEAN NOT NULL DEFAULT FALSE;
