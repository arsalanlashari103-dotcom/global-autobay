/* ============================================================================
   Global AutoBay — Supabase connection settings
   ----------------------------------------------------------------------------
   WHERE THE REAL VALUES COME FROM:
     Supabase Dashboard  →  your project  →  Settings  →  API
       • "Project URL"      →  paste into AUTOBAY_SUPABASE_URL below
       • "anon public" key  →  paste into AUTOBAY_SUPABASE_ANON_KEY below

   The anon key is safe to ship in the browser: Row Level Security in
   schema.sql is the security boundary. NEVER put the "service_role" key here.

   Until both placeholders below are replaced with real values, the app runs
   exactly like the original — on its built-in demo data, with no errors and
   no visible change. (The data layer in index.html checks for "YOUR-".)
   ============================================================================ */

window.AUTOBAY_SUPABASE_URL = 'https://ybsnjiqctqxdukypyrvq.supabase.co';
window.AUTOBAY_SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Inlic25qaXFjdHF4ZHVreXB5cnZxIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTYwNDI5MTgsImV4cCI6MjExMTYxODkxOH0.IPgiBpbHdzyupjWQYnoQinxCV7hBD9GKh-4ZCmZdTGs';
