# The Olive Table — Restaurant Reservation System

The Olive Table is a web-based restaurant reservation system built for managing table bookings end to end. Guests can check availability, choose tables, submit reservation details, and pay a deposit through PayHere. Restaurant staff can sign in to manage reservations, seating, customers, billing, and day-to-day operations from role-based dashboards.

## Tech Stack

- **Framework:** Next.js 16 (App Router) + React 19
- **Language:** TypeScript
- **Styling:** Tailwind CSS 4
- **Backend / Database:** Supabase (Postgres, Auth, RPC functions)
- **Payments:** PayHere (Sri Lanka) checkout + server-side notification verification
- **PDF Receipts:** `@react-pdf/renderer`
- **UI Utilities:** Lucide React icons, Sonner toasts

## Main Features

- Public reservation flow (date/time/guest selection, table selection, guest details)
- Deposit-based booking confirmation via PayHere
- Reservation confirmation and downloadable PDF receipt
- Staff authentication with role-based access (`admin`, `manager`, `staff`)
- Manager/staff dashboards for reservations, tables, customers, and billing
- Admin overview and restaurant settings (deposit per table)

## Prerequisites

- [Node.js](https://nodejs.org/) 20+ (recommended)
- npm (comes with Node.js)
- A [Supabase](https://supabase.com/) project
- A [PayHere](https://www.payhere.lk/) merchant account (sandbox is fine for local development)

## Local Setup

### 1. Clone the repository

```bash
git clone <your-repo-url>
cd olive-table-resturant-reservation-system
```

> If your repository root contains this project folder, make sure you run the following commands from inside the `olive-table-resturant-reservation-system` directory.

### 2. Install dependencies

```bash
npm install
```

### 3. Configure environment variables

Create a local environment file from the example:

```bash
# Windows (PowerShell)
Copy-Item .env.example .env.local

# macOS / Linux
cp .env.example .env.local
```

Then open `.env.local` and fill in the values:

| Variable | Description |
|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Your Supabase project URL (Project Settings -> API) |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Your Supabase publishable/anon key (Project Settings -> API) |
| `SUPABASE_SECRET_KEY` | Your Supabase secret/service role key (Project Settings -> API). Keep this private. |
| `PAYHERE_MODE` | `sandbox` for local testing, `live` for production |
| `PAYHERE_MERCHANT_ID` | Your PayHere merchant ID |
| `PAYHERE_MERCHANT_SECRET` | Your PayHere merchant secret |
| `APP_BASE_URL` | Local app URL, e.g. `http://localhost:3000/` |
| `PAYHERE_NOTIFICATION_BASE_URL` | Public HTTPS URL PayHere can call for payment notifications |

**PayHere local note:** PayHere sends payment notifications to your server. For local development, expose your app with a public HTTPS tunnel (for example, [ngrok](https://ngrok.com/)) and set `PAYHERE_NOTIFICATION_BASE_URL` to that tunnel URL. `APP_BASE_URL` can remain your local `http://localhost:3000/`.

### 4. Set up the Supabase database

This project expects specific tables and RPC functions. A ready-to-run SQL script is included:

1. Open your Supabase project dashboard.
2. Go to **SQL Editor** -> **New query**.
3. Copy the contents of [`supabase/schema.sql`](./supabase/schema.sql) and run it.

The script creates the required tables (`customers`, `restaurant_settings`, `restaurant_tables`, `table_combinations`, `reservations`, `reservation_tables`, `payments`), the RPC functions used by the app (`create_reservation`, `get_booked_tables`, `process_payhere_notification`), and a small sample set of tables/combinations you can adjust.

### 5. Seed default staff accounts (optional but recommended)

The app includes a seed script that creates default admin/manager/staff accounts in Supabase Auth:

```bash
npx tsx scripts/seed-default-users.mts
```

The default accounts are defined in [`lib/auth/default-accounts.ts`](./lib/auth/default-accounts.ts). Change these passwords after your first real deployment.

### 6. Run the development server

```bash
npm run dev
```

Open [http://localhost:3000](http://localhost:3000) in your browser.

## Useful Scripts

```bash
npm run dev    # Start the local development server
npm run build  # Create a production build
npm run start  # Start the production server
npm run lint   # Run ESLint
```

## Project Notes

- Staff sign-in: `/login`
- Manager dashboard: `/manager`
- Staff dashboard: `/dashboard`
- Admin pages: `/admin`
- The reservation system stores reservation times using the Asia/Colombo (`+05:30`) time offset.
- After setting up the database, review the seeded restaurant tables/combinations in Supabase to match your real restaurant layout.
