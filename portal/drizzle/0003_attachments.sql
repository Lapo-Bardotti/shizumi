CREATE TABLE "attachment" (
	"id" text PRIMARY KEY NOT NULL,
	"client_id" text NOT NULL,
	"report_id" text NOT NULL,
	"name" text NOT NULL,
	"content_type" text NOT NULL,
	"size" integer NOT NULL,
	"sha256" text NOT NULL,
	"created_at" timestamp with time zone NOT NULL
);
--> statement-breakpoint
ALTER TABLE "attachment" ADD CONSTRAINT "attachment_client_id_client_id_fk" FOREIGN KEY ("client_id") REFERENCES "public"."client"("id") ON DELETE no action ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "attachment_report" ON "attachment" USING btree ("client_id","report_id");--> statement-breakpoint
-- Same second wall as 0002: portal reads of attachment metadata run as portal_reader, bound to one client.
GRANT SELECT ON "attachment" TO portal_reader;--> statement-breakpoint
ALTER TABLE "attachment" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
CREATE POLICY "attachment_owner" ON "attachment" FOR ALL TO PUBLIC USING (current_user <> 'portal_reader') WITH CHECK (current_user <> 'portal_reader');--> statement-breakpoint
CREATE POLICY "attachment_reader" ON "attachment" FOR SELECT TO portal_reader USING ("client_id" = current_setting('app.client_id', true));
