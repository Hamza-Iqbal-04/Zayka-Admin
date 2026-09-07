# MBB AI Tech Architect Interview Master Guide & Cheat Sheet
**Target Practices:** McKinsey Digital, BCG X / BCG Platinion, Bain Vector / ADAPT (Middle East & Doha)

---

## 1. Structure of MBB Tech Architect Interviews

MBB interviews for Tech Architects evaluate your ability to **design resilient, scalable, and cost-effective technical architectures** and communicate complex technical trade-offs clearly to technical leaders and executive stakeholders.

Each interview round (typically 45–60 minutes) is split into two halves:
1. **Personal Experience Interview (PEI) / Behavioral (15–20 mins):** Technical problem-solving, overcoming tough engineering constraints, handling architectural disagreements, and system resilience under crisis.
2. **Tech Architecture Case / System Design (25–35 mins):** Designing distributed systems, event-driven pipelines, aggregator ingestion architectures, hardware microservices, and LLM / Edge AI systems.
3. **Q&A with the Partner / Director (5 mins):** High-level discussion on cloud, microservices, and AI architecture trends in Qatar and the GCC.

---

## 2. The MBB Tech Architecture Framework

When asked to design a system (e.g., *"Design an omnichannel food delivery and restaurant operating system across the GCC"*), structure your response clearly:

```
┌────────────────────────────────────────────────────────────────────────┐
│                      1. REQUIREMENTS & SCALE ESTIMATION                 │
│  - Functional Scope: Ingestion, Order Lifecycle, POS, KDS, Dispatch    │
│  - Scale & Throughput: Orders/sec, Peak concurrency, Latency SLAs      │
│  - Constraints: Network dropouts, 3rd-party API rate limits            │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   ▼
┌────────────────────────────────────────────────────────────────────────┐
│                   2. HIGH-LEVEL ARCHITECTURAL TOPOLOGY                 │
│  - Edge Tier: Local POS & Server terminals with offline DB (Drift)     │
│  - Hardware Microservice Tier: QorePrint (Local REST Daemon on :18888) │
│  - Ingestion Layer: Webhooks & API clients (Talabat, Snoonu, Rafeeq)   │
│  - Core Services: Order state machine, Inventory triggers, Ledger      │
│  - Cloud Infrastructure: Cloud Functions, Firestore, OCI, WebSockets   │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   ▼
┌────────────────────────────────────────────────────────────────────────┐
│              3. RESILIENCE, INTEGRITY & SECURITY                       │
│  - Offline-First 3-Tier Sync: Local queue, idempotent cloud sync       │
│  - Cyber Security: Webhook secret verification, AES-256 DRM            │
│  - Hardware / Peripherals: Thermal ESC/POS printing, Bluetooth/Network │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   ▼
┌────────────────────────────────────────────────────────────────────────┐
│                  4. AI / GENAI INTEGRATION & UNIT ECONOMICS            │
│  - Conversational AI: Structured JSON schemas (`responseSchema`)       │
│  - Guardrails: Refusal gates, prompt token budgeting, Mini-RAG         │
│  - Infrastructure Economics: Read-through caching, zero-cost OTP       │
└────────────────────────────────────────────────────────────────────────┘
```

---

## 3. Real System Blueprints from Your Desktop Codebases

### System 1: Distributed Omnichannel Restaurant OS & Hardware Microservices (Qore OS)
* **Real Components:** `Admin` (Dashboard & Floor Canvas), `Server` (Waiter app), `Customer` (Ordering app), `Driver` (Delivery app), Cloud Functions, and `QorePrint` daemon.
* **Key Architecture Highlights:**
  1. **QorePrint Hardware Microservice:** Designed a standalone Windows background daemon (`qoreprint.exe`) and automated batch installer (`Install-QorePrint.bat`) hosting an HTTP REST server on port 18888. It allows browser web apps and LAN tablets to bypass browser sandbox restrictions and silently output raw ESC/POS commands directly to USB, Network, and Bluetooth POS receipt printers without dialog prompts.
  2. **Multi-Aggregator Ingestion Pipeline:** Built standardized clients for **Talabat**, **Snoonu**, **Rafeeq**, and **Keeta** with unified data normalizers (`aggregatorOrderIngestion.js`, `rafeeqMapper.js`) mapping disparate external order formats into a canonical internal schema.
  3. **3-Tier Offline-Resilient Data Sync:** Edge nodes maintain local SQLite/Drift databases. Orders placed offline are queued locally and synced with conflict resolution algorithms once connection is re-established.
  4. **Event-Driven Inventory Deductions:** Cloud triggers (`ingredientTriggers.js`, `menuItemTriggers.js`) automatically calculate raw material stock consumption in real-time across multiple physical branch inventories.

---

### System 2: On-Device Edge AI & Voice Pipeline (Private Tavern Architecture)
* **Real Components:** Flutter + Dart FFI + embedded `llama.cpp` + Swift CoreML (`PocketTTS`) + Metal GPU acceleration.
* **Key Architecture Highlights:**
  1. **On-Device Inference:** Quantized GGUF models (`q8_0`, `FlashAttention.auto`) running directly on Apple Silicon / mobile hardware with 50% memory reduction.
  2. **Dynamic Long-Term Memory (Mini-RAG):** Propositional fact extraction (`StoryKnowledge`) categorizing entities into 8 dynamic states (characters, relationships, world state, inventory).
  3. **Two-Stage Token Compactor:** Autonomous memory summarizer and exact tokenizer passes that compress accumulated context when approaching token limits.
  4. **ANE Streaming Neural Voice Engine:** Swift CoreML streaming TTS with progressive token accumulation (`SpeechChunkAccumulator`), `Mutex` hardware locking, and iOS memory pressure hooks (`didHaveMemoryPressure`).

---

### System 3: Production Conversational GenAI & Trilingual NLP (Zayka Bot Architecture)
* **Real Components:** Node.js, Express, Firebase Admin, Google Gemini API (`@google/generative-ai`), MyFatoorah Payment Gateway.
* **Key Architecture Highlights:**
  1. **Strict Structured Outputs:** Enforcing schema contracts (`responseSchema`) with Google Gemini to guarantee deterministic JSON order payloads from unstructured natural text in English, Gulf Arabic, and Romanized Urdu.
  2. **Payment Rail Webhooks:** Generating automated MyFatoorah payment invoice links and processing asynchronous payment confirmation webhooks with cryptographic validation.
  3. **Zero-Cost Authentication Microservice:** Headless Baileys WhatsApp OTP engine (`@whiskeysockets/baileys`) with socket lifecycle tear-down (`destroySocket`) and exponential backoff retry loops, saving 27,000 QAR annually in SMS fees.

---

## 4. Personal Experience Interview (PEI) Real Stories (STAR-L Format)

### Story 1: Overcoming Browser Sandbox & Hardware Constraints (QorePrint Microservice)
* **Question:** *"Describe a time you solved a tough technical constraint by architecting a custom tool or service."*
* **Situation:** Restaurant web dashboards and mobile tablets could not silently print thermal receipts to local POS printers due to modern web browser sandbox security constraints (which force a user print dialog on every ticket).
* **Task:** Build a lightweight, secure local microservice to enable silent, instant thermal ESC/POS receipt printing across local networks.
* **Action:** Architected **QorePrint**, a standalone background daemon (`qoreprint.exe`) in Dart/C running an HTTP REST server on port 18888 bound to `0.0.0.0` and `127.0.0.1`. Created an automated Windows batch installer (`Install-QorePrint.bat`) to configure Windows auto-startup registry entries, firewall rules, and logging. The web dashboard dispatches raw ESC/POS byte payloads via HTTP POST directly to the daemon.
* **Result:** Enabled zero-click, sub-second thermal printing across multiple store printers simultaneously from any web browser or LAN waiter tablet.
* **Learnings:** When standard web environments lack low-level hardware access, building a decoupled local microservice daemon bridges the gap cleanly.

---

### Story 2: Cloud Unit Economics & Infrastructure Optimization
* **Question:** *"Tell me about a time you optimized a system under strict resource or financial constraints."*
* **Situation:** At IngridTech, enterprise clients in Qatar were running high-volume ordering across multiple store locations, leading to excessive cloud database reads and escalating third-party SMS OTP costs.
* **Task:** Re-engineer the cloud architecture and authentication infrastructure to slash operational expenses without sacrificing reliability or real-time performance.
* **Action:** 
  1. Profiled Firestore query patterns and identified redundant polling. Re-architected the data layer with denormalized caching and query batching (~42 reads per order).
  2. Replaced paid third-party SMS authentication with a custom headless Baileys WhatsApp OTP microservice featuring automated socket reconnection and garbage collection.
* **Result:** Reduced cloud baseline OPEX to ~5 QAR/month per client store for 1,190+ daily orders, and eliminated 100% of external SMS OTP fees (saving 27,000 QAR annually) with 99.9% uptime.
* **Learnings:** Deep profiling of database access patterns and questioning external API dependencies yields massive infrastructure efficiency.

---

### Story 3: Managing High-Reliability Systems during Network Failures
* **Question:** *"Describe a complex technical challenge you solved where failure was not an option."*
* **Situation:** In high-volume Qatar restaurants, kitchen operations and billing cannot stop when internet connections drop or fluctuate during peak hours.
* **Task:** Design a fail-safe architecture ensuring continuous local operations and guaranteed zero data loss upon reconnect.
* **Action:** Engineered a 3-tier offline-first sync architecture using reactive Drift/SQLite local databases. Decoupled local POS transactions, 18 distinct inventory operation types, and attendance records into persistent local write-ahead queues with automated idempotent cloud synchronization and conflict resolution.
* **Result:** Zero transaction or inventory data loss across client franchises during network blackouts, with seamless background cloud state reconciliation.
* **Learnings:** In mission-critical retail environments, local-first architecture with asynchronous sync is essential for operational resilience.
