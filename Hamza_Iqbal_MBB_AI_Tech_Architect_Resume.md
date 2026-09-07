# HAMZA IQBAL ZARIWALLA

**AI TECH ARCHITECT & DISTRIBUTED SYSTEMS ENGINEER**  
Doha, Qatar | hamzaiqbal0421@gmail.com | +974 [Phone Number] | Available Immediately (QID Holder)  
[LinkedIn Profile] | [GitHub Profile]

---

## PROFESSIONAL SUMMARY

Hands-on **AI Tech Architect & Systems Engineer** with 5+ years of engineering experience architecting scalable cloud platforms, on-device AI inference engines, and enterprise digital solutions across Qatar and the GCC. Proven track record leading the technical architecture and end-to-end digital transformation of multi-app platforms (**Qore OS**, **SendIt**) deployed across high-volume restaurant and retail franchises in Qatar. Combines deep expertise in **Hyperscalers & Cloud Architecture (Oracle Cloud Infrastructure Architect Associate Certified)**, **Cyber Resilience (Cisco Network Defense Certified)**, **Microservices & Hardware Daemons (QorePrint Windows Daemon, Baileys OTP)**, **Food Aggregator Integrations (Talabat, Snoonu, Rafeeq, Keeta)**, **DevOps & Automated Testing**, and **Enterprise Generative AI & On-Device ML**. Bilingual in English and Gulf Arabic NLP processing; resident in Doha with a valid QID.

---

## CORE TECHNICAL COMPETENCIES & ARCHITECTURE DOMAINS

- **Cloud Computing & Hyperscaler Architecture:** **Oracle Cloud Infrastructure (OCI Architect Associate Certified)**, Google Cloud Platform (GCP), Firebase Ecosystem (Cloud Functions, Firestore, Security Rules, FCM), Docker Containerization, Multi-Tier Cloud Deployments, Microservices Architecture.
- **Artificial Intelligence & Machine Learning:** Enterprise Generative AI (Google Gemini API, Structured JSON Schemas / `responseSchema`, Function Calling), Edge AI & On-Device Inference (`llama.cpp`, Apple Silicon Metal GPU Acceleration, `q8_0` KV Cache Quantization), Dynamic Long-Term Memory & Mini-RAG, Automated AI Benchmark Suites (`IslamicEvaluationRunner`), Trilingual NLP (Gulf Arabic, Romanized Urdu, English).
- **Cyber Resilience, Security & Fault Tolerance:** **Cisco Cybersecurity & Network Defense Certified**, 3-Tier Offline-First Sync Architecture (Guaranteed Zero Data Loss during Network Failures), Cryptographic Audit Trails, AES-256 Encryption, Multi-Layer DRM Protection, Secure Webhook Signature Verification.
- **Microservices, Hardware Daemons & Integrations:** **QorePrint** (Standalone Windows daemon `qoreprint.exe` & automated batch installer `Install-QorePrint.bat` for silent ESC/POS thermal printing over LAN), **Baileys Headless WhatsApp Automation** (`@whiskeysockets/baileys`), Qatar Delivery Aggregator Middleware (**Talabat**, **Snoonu**, **Rafeeq**, **Keeta**), **MyFatoorah** Payment Gateway Webhooks.
- **DevOps, CI/CD & Agile Engineering:** Automated Integration Testing (`featureGate.test.js`, API unit tests), Cloud Function & Database Deployment Automation, Environment Secret Management, Feature Flags & Release Gating (`featureGate.js`, `feature_presets.js`), Version Control & Agile Iterative Delivery.
- **Systems & Mobile Architecture:** Flutter (iOS, Android, Web), Dart, Swift (CoreML Apple Neural Engine, Method Channels), Drift/SQLite Reactive Databases (FFI), Real-Time Floor Canvas Engines, Kitchen Display Systems (KDS), ESC/POS Thermal Printing (`printing`, `pdf`), Agora RTC Audio Networks.

---

## PROFESSIONAL EXPERIENCE

### **IngridTech Web Solutions W.L.L** — Doha, Qatar

**Lead AI Solutions Architect & Technical Systems Lead** | _Nov 2022 – Present_

- **Architected 'Qore OS' Platform Transformation:** Designed and deployed a multi-tier enterprise operating platform unifying Admin Dashboards, Server/Waiter terminals, Customer apps, Kitchen Display Systems (KDS), and Driver logistics across high-volume franchises in Qatar.
- **Engineered 'QorePrint' Local Hardware Microservice:** Architected a standalone background printing daemon (`qoreprint.exe`) and automated Windows deployment script (`Install-QorePrint.bat`) hosting an HTTP REST server on port 18888; allowed web applications and LAN-connected waiter tablets to bypass browser sandbox limitations and silently dispatch raw ESC/POS thermal receipts to USB, Network, and Bluetooth POS printers with zero popups and automatic Windows startup.
- **Engineered Delivery Aggregator Ingestion Middleware:** Architected standardized API clients, status synchronization engines, and payload normalizers for Qatar’s major food delivery aggregators: **Talabat**, **Snoonu**, **Rafeeq**, and **Keeta** (`aggregatorOrderIngestion.js`, `rafeeqMapper.js`).
- **Architected a 3-Tier Cyber-Resilient Offline Sync Engine:** Engineered decoupled local SQLite/Drift databases across 18 distinct inventory operation types, POS transactions, and attendance records, guaranteeing 100% data integrity and zero business disruption during network outages.
- **Built Autonomous Trilingual Conversational AI (Zayka Bot):** Engineered an AI ordering engine with Node.js, Express, and Google Gemini utilizing strict JSON schema enforcement (`responseSchema`), processing complex natural language transactions in Gulf Arabic, English, and Romanized Urdu integrated with MyFatoorah payment rails.
- **Developed Zero-Cost WhatsApp Authentication Microservice:** Built a headless Baileys WhatsApp OTP service with custom connection lifecycle management (`destroySocket`, exponential backoff retry), saving clients 27,000 QAR annually with 99.9% uptime.
- **Optimized Cloud Infrastructure Unit Economics:** Re-architected data pipelines on Firebase and Gemini to handle 1,190+ daily orders per client at an ultra-lean baseline infrastructure OPEX of ~5 QAR/month (~$1.37/mo) via denormalized caching and query batching.
- **Architected 'SendIt' Quick-Commerce Logistics:** Designed an on-demand delivery platform featuring real-time geospatial driver dispatch, Agora RTC VoIP calling (`agora_rtc_engine`, `flutter_callkit_incoming`), OpenStreetMap tracking, and offline POS sync.
- **Implemented DevOps, Testing & Feature Gating:** Established automated unit testing suites for aggregator clients, database migrations, and feature gating frameworks (`featureGate.js`, `feature_presets.js`) to enable seamless rollouts across client locations.

### **Celetel Technologies Pvt Ltd** — India

**Python Backend & Cloud Systems Engineer** | _June 2022 – Oct 2022_

- **Architected High-Throughput Microservices:** Developed RESTful API gateways and microservices using Python (FastAPI, Django) to ingest and process high-volume telecommunication data streams.
- **Optimized Database Performance & Latency:** Re-indexed PostgreSQL databases, refactored query execution plans, and tuned connection pools, slashing peak-traffic API latency by 35%.
- **Containerized Microservices:** Deployed backend services using Docker containers with automated test suites to ensure consistent staging-to-production releases.

### **IngridTech Pvt Ltd** — India

**Full-Stack & Mobile Software Engineering Intern** | _June 2020 – Sept 2021_

- **Delivered Custom Enterprise & SMB Solutions:** Developed cross-platform mobile apps and CRM modules using Flutter and Python Django backends.
- **Engineered Cyber-Resilient DRM Security:** Built an enterprise anti-piracy DRM security engine with AES-256 client-side encryption, dynamic watermarking, and secure offline media rendering.

---

## FEATURED AI & SYSTEMS ENGINEERING PROJECTS

### **Private Tavern — On-Device Edge AI & Neural Voice Engine**

_Tech Stack: Flutter, Swift, CoreML, Metal GPU, llamadart, llama.cpp, FluidAudio, Drift SQLite, Riverpod_

- **Architected 100% On-Device AI Inference:** Executed local GGUF models on mobile devices via embedded `llama.cpp` tuned with Metal GPU acceleration and `q8_0` KV cache quantization, reducing RAM usage by 50%.
- **Built Dynamic Long-Term Memory & Mini-RAG:** Developed `StoryKnowledge` propositional fact extraction across 8 living-state categories (characters, relationships, world state, inventory) to eliminate context amnesia.
- **Engineered Two-Stage Token Compactor & Context Budgeter:** Implemented autonomous memory summarization and exact tokenizer passes to compress context exceeding token limits.
- **Built Swift CoreML Streaming Neural TTS (`PocketTTS`):** Developed an Apple Neural Engine (ANE) voice engine with `SpeechChunkAccumulator`, `Mutex` hardware concurrency locking, back-pressure audio streaming, and iOS memory pressure hooks (`didHaveMemoryPressure`).

### **AIDeen — Privacy-First Islamic AI Engine with Automated Evaluation Suite**

_Tech Stack: Flutter, llama.cpp, Local GGUF Inference, Hybrid RAG, Drift DB, Dart FFI_

- **Architected Comparative Multi-School Reasoning:** Built an offline AI engine analyzing and contrasting rulings across Islamic jurisprudential schools (Hanafi, Maliki, Shafi'i, Hanbali).
- **Developed Automated AI Evaluation Suite (`IslamicEvaluationRunner`):** Engineered an empirical benchmarking suite scoring LLM outputs across anchor retrieval density, citation exactness, and latency.
- **Implemented Epistemic Humility Guardrail:** Designed an evidence density scorer that triggers refusal fallback protocols when verifiable canonical evidence is absent.

---

## EDUCATION & TECHNICAL CERTIFICATIONS

**Bachelor of Technology in Computer Science & Engineering (B.Tech)**  
_SSS Institute of Technology (Graduated 2022)_

**Certifications:**

- **Oracle Cloud Infrastructure (OCI) Architect Associate** (2024)
- **Cisco Cybersecurity & Network Defense** (2023)
- **IBM Certified AI Developer** (2025)
- **Build Real World AI Applications with Gemini** (2025)

---

## LANGUAGES & REGIONAL CONTEXT

- **Languages:** English (Fluent / Professional), Arabic (Gulf Arabic NLP & Dialectal Understanding), Hindi/Urdu (Fluent)
- **Location & Status:** Resident in Doha, Qatar (Valid QID Holder, Immediate Availability), Deep domain expertise in GCC payment gateways (MyFatoorah) and Qatar food delivery networks (Talabat, Snoonu, Rafeeq, Keeta).
