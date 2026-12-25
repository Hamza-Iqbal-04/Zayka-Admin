# QORE OS — Product Overview & Architecture Guide

> **Document Purpose:** Clean, product-focused overview of **Qore OS** (All-in-One Restaurant Operating System) for partner and technical reviewers. Designed for NotebookLM ingestion and executive slide generation.

---

## 1. What Is Qore OS?

Qore OS is a unified, cloud-first **Restaurant Operating System** built for modern multi-branch restaurants, cafés, QSRs, and hospitality groups in the GCC and Qatar.

Instead of stitching together separate tools for POS billing, kitchen screens, waiter tablets, driver tracking, customer ordering, WhatsApp bots, inventory, and staff payroll, Qore connects every operational surface to **one real-time Google Cloud & Firebase database**.

### Core Problems Qore Solves
- **Tool Fragmentation:** Replaces disconnected POS, kitchen, delivery, ordering, inventory, and HR tools with a single synchronized platform.
- **Manual Order Re-Entry:** Digital, QR, web, and WhatsApp orders flow directly to the POS and Kitchen Display System (KDS) in under 200 milliseconds.
- **Out-of-Stock Friction:** Marking an item out of stock ("86") on the POS updates digital ordering channels automatically to prevent cancelled orders.
- **Inventory Blindness & Food Waste:** Recipe-level Bill of Materials (BOM) depletion, photo-verified waste logs, and Actual vs. Theoretical variance expose shrinkage in exact currency.
- **Payroll & Attendance Friction:** Multi-app clock-in with server-verified timestamps eliminates buddy-punching and automates monthly payroll calculations.
- **Internet Outage Downtime:** Three independent offline sync engines keep POS billing, inventory operations, and staff attendance running seamlessly when local internet drops.

---

## 2. The Connected Qore OS Ecosystem

Every app in Qore reads from and writes to one shared real-time data layer:

1. **Admin Command Centre & Cloud POS** (Web, Tablet, Desktop)
2. **Waiter / Server Mobile App** (iOS & Android)
3. **Driver Delivery App** (iOS & Android)
4. **Customer Channels** (Mobile App, White-Label Web Store, QR Table Ordering, Self-Service Kiosk, Branded Website)
5. **WhatsApp AI Ordering Bot** (Conversational Ordering via Official Meta Cloud API)

---

## 3. Product Surfaces in Detail

### Surface 1: Admin Command Centre & Cloud POS
- **Unified Omnichannel POS:** Handles Dine-In, Takeaway, Delivery, Pickup/Vehicle, and Bulk/Catering orders on a single counter screen.
- **Interactive 2D Floor Plan & Split Billing:** Visual table map (available, occupied, reserved, dirty, QR active), merge/split tables, and itemized split billing across multiple payment tenders.
- **Kitchen Display System (KDS):** Real-time digital ticket queue with station routing (Main, Grill, Fryer, Beverage), color-coded SLA prep timers, order recall, and two-way "Ready" alerts to waiters and drivers.
- **Self-Service Kiosk:** Built-in 8-screen guest self-ordering flow with offline image caching and manager PIN controls.
- **Live Executive Dashboard & AI BI ("Ask Qore"):** Real-time branch revenue, channel breakdown, automated 07:00 AM morning briefings, and natural-language Q&A powered by Google Gemini.
- **Financial Controls:** Blind cash drawer closing, X/Z shift reports, expense logging with receipt photos, P&L statements, and PDF/Excel/CSV exports.

### Surface 2: Waiter / Server Mobile App
- **Table-Side Ordering:** Live grid/list table statuses, full modifiers and variants, and instant KOT routing to kitchen printers or KDS.
- **Line-Busting Takeaway Mode:** Dedicated takeaway entry screen for peak-hour queue relief.
- **QR Service Request Alerts:** Instant sound/vibration alerts when dine-in guests tap *Call Waiter* or *Request Bill* on their phones, with atomic claim locking so two waiters never duplicate effort.
- **Tableside Settlement & Printing:** Itemized split billing, payment settlement, and ESC/POS receipt printing from the waiter device.
- **Geofenced Attendance & Leave:** Waiters clock in/out and submit leave requests directly inside the app with branch geofencing.

### Surface 3: Driver Delivery App & Fleet Logistics
- **Live Assignment Offers:** Real-time dispatch overlay with countdown timer, accept/reject actions, and automated nearest-rider assignment.
- **GPS Navigation & Tracking:** Live OpenStreetMap/GPS location streaming visible to both branch managers and customers.
- **Qatar-Native Address Formatting:** Structured Zone, Street, Building, Floor, and Flat details for accurate doorstep delivery.
- **Driver Earnings & COD Ledger:** Transparent base pay, per-order commissions, delivery history, and cash-on-delivery reconciliation.
- **Private In-App Communication:** Encrypted in-app customer chat and Agora voice calling active only during delivery—protecting personal phone numbers.
- **Driver Attendance:** Clock-in/out tied directly to shift availability and payroll.

### Surface 4: Direct Customer Channels (App, Web, QR & Website)
- **White-Label Web Store & Mobile App:** Bilingual (Arabic/English) ordering with guest checkout or phone/email OTP, nearest branch detection, interactive map pin picker, online payments (MyFatoorah) or COD, and live order tracking.
- **Customer AI Chat & Voice Ordering:** Built-in menu recommendation chat and speech-to-text voice ordering.
- **Zero-Download QR Table Ordering:** Instant browser-based table menu where multiple guests at the same table share a live synchronized cart, reorder rounds, call the waiter, or request the bill.
- **Loyalty Wallet, Promos & Feedback:** Configurable loyalty points and holds, coupons, combo meals, promo sales, and post-order star ratings.

### Surface 5: WhatsApp AI Ordering Bot
- **Natural-Language Conversational Ordering:** Powered by Google Gemini, guests order by texting naturally in English, Arabic, Gulf Arabic, or Romanized Urdu—no rigid numbered menus.
- **Smart Menu & Dietary Discovery:** Understands dietary queries (vegetarian, spicy, healthy, vegan, gluten-free), combos, variants, upsells, and one-tap reordering from past orders.
- **Live GPS Pin & Address Parsing:** Guests drop a WhatsApp location pin; the bot calculates branch distance, validates delivery radius, sets delivery fees, and parses Qatar Zone/Building/Floor/Flat addresses.
- **In-Chat Checkout & Live Updates:** Sends MyFatoorah payment links or confirms COD, generates digital receipts, and pushes live kitchen/rider status updates directly into POS and KDS.

---

## 4. Backoffice ERP: Inventory, Central Kitchen & HR/Payroll

- **Inventory & BOM Recipes:** Ingredient tracking, batch/expiry alerts, automatic recipe depletion per sale, stocktakes with approve/reject workflow, and Actual vs. Theoretical variance tracking.
- **Procurement & Vendor Price Protection:** Supplier price lists, minimum order quantities (MOQs), purchase requests (PR) that auto-split into per-supplier Purchase Orders (POs) with live price-change validation, and automated PO emailing.
- **Central Kitchen & Commissary:** Digital branch requisitions, HQ approval, in-transit stock transfers with manifest tracking, and production batches measuring actual vs. expected yield.
- **HR, Attendance & Qatar WPS Payroll:** Server-clamped timestamps (preventing clock manipulation), leave management, automated overtime/deduction payroll runs, audit-safe payroll locking, bilingual PDF payslips, and Qatar MADLSA/QCB Wage Protection System (WPS) SIF export.

---

## 5. Technical Architecture & Reliability

- **Cloud Infrastructure:** Built on Google Cloud & Firebase (Firestore real-time sync, Cloud Functions, Cloud Messaging, Firebase Auth).
- **Three Independent Offline Sync Engines:**
  1. **POS Sync Engine:** Offline dine-in/takeaway order capture and ticket reconciliation on reconnect.
  2. **Inventory Sync Engine:** Queues 18 distinct inventory operation types offline.
  3. **HR Attendance Sync Engine:** Queues 9 HR operation types offline with tamper-proof timestamps.
- **Security & Governance:** Granular Role-Based Access Control (RBAC), Manager PIN overrides for sensitive POS actions, duplicate receipt watermarking, and multi-branch tenant isolation.
