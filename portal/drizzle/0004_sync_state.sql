-- a member's pages say when the last update sent for what they see was refused. The read runs as
-- portal_reader bound to one client, the same second wall as 0002 and 0003; only the owner writes this table.
-- Only the columns the sync-error check reads: operation ids, actions and revisions stay with the owner.
GRANT SELECT ("id", "client_id", "resource", "at", "result") ON "admin_event" TO portal_reader;--> statement-breakpoint
ALTER TABLE "admin_event" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
CREATE POLICY "admin_event_owner" ON "admin_event" FOR ALL TO PUBLIC USING (current_user <> 'portal_reader') WITH CHECK (current_user <> 'portal_reader');--> statement-breakpoint
CREATE POLICY "admin_event_reader" ON "admin_event" FOR SELECT TO portal_reader USING ("client_id" = current_setting('app.client_id', true));
