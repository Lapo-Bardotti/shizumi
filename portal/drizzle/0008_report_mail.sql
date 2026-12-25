ALTER TABLE "membership" ADD COLUMN "report_mail" text DEFAULT 'none' NOT NULL;--> statement-breakpoint
-- Who had report e-mails on keeps exactly what they had: new reports only.
UPDATE "membership" SET "report_mail" = 'new' WHERE "report_emails";--> statement-breakpoint
ALTER TABLE "membership" DROP COLUMN "report_emails";
