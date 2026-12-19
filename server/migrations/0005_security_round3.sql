-- Security review, round 3: a record of what the admin dashboard did.
-- There is one shared admin token, so this log is how you find out what was
-- done with it, and from where. Nothing is ever deleted from it by the app.
CREATE TABLE admin_audit (
    id          UUID PRIMARY KEY,
    at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    ip          TEXT NOT NULL,
    action      TEXT NOT NULL,
    target      TEXT,
    detail      JSONB
);
CREATE INDEX admin_audit_at ON admin_audit(at);
