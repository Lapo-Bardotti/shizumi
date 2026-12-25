CREATE SEQUENCE "public"."github_evidence_cursor" INCREMENT BY 1 MINVALUE 1 MAXVALUE 9223372036854775807 START WITH 1 CACHE 1;--> statement-breakpoint
CREATE TABLE "github_delivery" (
	"id" text PRIMARY KEY NOT NULL,
	"event" text NOT NULL,
	"body_hash" text NOT NULL,
	"installation_id" bigint,
	"repository_id" bigint,
	"payload" jsonb,
	"state" text NOT NULL,
	"attempts" integer DEFAULT 0 NOT NULL,
	"next_attempt_at" timestamp with time zone NOT NULL,
	"last_error" text,
	"received_at" timestamp with time zone NOT NULL,
	"processed_at" timestamp with time zone
);
--> statement-breakpoint
CREATE TABLE "github_evidence" (
	"key" text PRIMARY KEY NOT NULL,
	"cursor" bigint NOT NULL,
	"installation_id" bigint NOT NULL,
	"repository_id" bigint NOT NULL,
	"kind" text NOT NULL,
	"external_id" text NOT NULL,
	"payload" jsonb NOT NULL,
	"source_updated_at" timestamp with time zone NOT NULL,
	"source" text NOT NULL,
	"needs_reconcile" boolean NOT NULL,
	"ingested_at" timestamp with time zone NOT NULL
);
--> statement-breakpoint
CREATE TABLE "github_installation" (
	"id" bigint PRIMARY KEY NOT NULL,
	"state" text NOT NULL,
	"updated_at" timestamp with time zone NOT NULL
);
--> statement-breakpoint
CREATE TABLE "github_repository" (
	"id" bigint PRIMARY KEY NOT NULL,
	"installation_id" bigint NOT NULL,
	"full_name" text NOT NULL,
	"updated_at" timestamp with time zone NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX "github_delivery_body" ON "github_delivery" USING btree ("body_hash");--> statement-breakpoint
CREATE INDEX "github_delivery_due" ON "github_delivery" USING btree ("state","next_attempt_at");--> statement-breakpoint
CREATE INDEX "github_evidence_cursor_idx" ON "github_evidence" USING btree ("cursor");--> statement-breakpoint
CREATE INDEX "github_evidence_repository" ON "github_evidence" USING btree ("repository_id");--> statement-breakpoint
CREATE INDEX "github_repository_installation" ON "github_repository" USING btree ("installation_id");