ALTER TABLE "membership" ADD COLUMN "report_emails" boolean DEFAULT false NOT NULL;--> statement-breakpoint
-- Row-level security as a second wall behind the filters of src/lib/access.ts.
-- Portal reads switch to this role inside a transaction that names the client; the publication API,
-- the owner console and the purge keep the connecting role, which RLS does not restrict.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'portal_reader') THEN
    CREATE ROLE portal_reader NOLOGIN NOBYPASSRLS;
  END IF;
END $$;--> statement-breakpoint
GRANT portal_reader TO CURRENT_USER;--> statement-breakpoint
GRANT USAGE ON SCHEMA public TO portal_reader;--> statement-breakpoint
GRANT SELECT ON "entity", "client", "membership" TO portal_reader;--> statement-breakpoint
ALTER TABLE "entity" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE "client" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE "membership" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
CREATE POLICY "entity_owner" ON "entity" FOR ALL TO PUBLIC USING (current_user <> 'portal_reader') WITH CHECK (current_user <> 'portal_reader');--> statement-breakpoint
CREATE POLICY "entity_reader" ON "entity" FOR SELECT TO portal_reader USING ("client_id" = current_setting('app.client_id', true));--> statement-breakpoint
CREATE POLICY "client_owner" ON "client" FOR ALL TO PUBLIC USING (current_user <> 'portal_reader') WITH CHECK (current_user <> 'portal_reader');--> statement-breakpoint
CREATE POLICY "client_reader" ON "client" FOR SELECT TO portal_reader USING ("id" = current_setting('app.client_id', true));--> statement-breakpoint
CREATE POLICY "membership_owner" ON "membership" FOR ALL TO PUBLIC USING (current_user <> 'portal_reader') WITH CHECK (current_user <> 'portal_reader');--> statement-breakpoint
CREATE POLICY "membership_reader" ON "membership" FOR SELECT TO portal_reader USING ("client_id" = current_setting('app.client_id', true));
