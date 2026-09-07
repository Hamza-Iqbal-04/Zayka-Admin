# HAMZA IQBAL ZARIWALLA

**AI SYSTEMS ENGINEER & APPLIED MACHINE LEARNING ARCHITECT**  
Doha, Qatar | hamzaiqbal0421@gmail.com | +974 70904594 | (QID Holder)

---

## PROFESSIONAL SUMMARY

High-impact **Applied AI Engineer & Systems Architect** with 5+ years of experience engineering production Generative AI platforms, Computer Vision & OCR pipelines, domain-specific RAG systems, and on-device Edge AI engines across Qatar and the GCC. Architected proprietary **Domain-Grounded RAG Pipelines (indexing canonical Quran & Hadith databases to eliminate hallucination)**, on-device dynamic long-term memory Mini-RAG (`StoryKnowledge`), and mobile document scanning & OCR entity extraction systems. Proven track record deploying multilingual GenAI systems (Google Gemini structured JSON pipelines in Gulf Arabic and English) and quantized GGUF models (`llama.cpp`, `q8_0` quantization). Certified in **IBM Certified AI Developer**, **Oracle Cloud Infrastructure (OCI Architect Associate)**, and **Cisco Cybersecurity & Network Defense**. Resident in Doha with a valid, transferable QID.

---

## CORE TECHNICAL COMPETENCIES & AI DOMAINS

- **RAG Architecture, LLMs & Hallucination Prevention:** Canonical Corpus RAG Grounding (Quran & Hadith indexed vector stores), Dynamic Long-Term Memory & Mini-RAG (`StoryKnowledge`), Propositional Fact Extraction, Two-Stage Token Compactor (`StoryKnowledgeCompactor`), Context Budgeting, Google Gemini API (Structured JSON Schemas / `responseSchema`, Function Calling), Automated Evaluation Benchmark Suites (`IslamicEvaluationRunner`, Citation Exactness, Epistemic Humility Refusal Gates), Trilingual NLP (Gulf Arabic, Romanized Urdu, English).
- **Autonomous AI Agents & Tool Calling:** Real-time client-side search routing and function-calling engines (autonomous web search tool calls, multi-provider entity resolution, candidate ranking), dynamic cart state machines, automated fallback triggers.
- **Computer Vision & Document OCR Pipelines:** Document Edge Detection & Perspective Correction (`google_mlkit_document_scanner`), Optical Character Recognition (`google_mlkit_text_recognition`), Named Entity Extraction & Regex Fallback Resolvers (`google_mlkit_entity_extraction`), Automated Address & Customer Profile Matching.
- **Speech AI & Neural Audio Streaming:** Streaming Neural TTS Engine (`PocketTTS`), Swift CoreML & Apple Neural Engine (ANE) hardware integration, Progressive Token Accumulation (`SpeechChunkAccumulator`), Audio Back-Pressure Queuing, Hardware `Mutex` Concurrency Synchronization, Audio Extraction & Analysis (`faster-whisper`, `torchaudio`).
- **Model Optimization & Edge AI:** Local Quantized GGUF Model Execution via embedded `llama.cpp` & Dart FFI, Apple Silicon Metal GPU Acceleration, `q8_0` KV Cache Quantization, `FlashAttention.auto`, OS Memory Pressure & Lifecycle Management (`didHaveMemoryPressure`).
- **Cloud Infrastructure, Backend & DevOps:** Oracle Cloud Infrastructure (OCI Architect Associate Certified), Google Cloud / Firebase (Cloud Functions, Firestore, Security Rules), Docker Containerization, Python (REST APIs, Microservices, Data Processing), Node.js, Express.js, RESTful APIs, WebSockets.
- **Security & Cyber Resilience:** Cisco Cybersecurity & Network Defense Certified, AES-256 Client-Side Encryption, Multi-Layer DRM Protection, Cryptographic Audit Logging, Tokenized Webhook Verification.

---

## PROFESSIONAL EXPERIENCE

### **IngridTech Web Solutions W.L.L** — Doha, Qatar

**Lead AI Solutions Architect & Technical Systems Lead** | _Nov 2022 – Present_

- **Architected 'Qore OS' Multi-Tier Ecosystem:** Designed and deployed an enterprise operating system connecting Admin Dashboards, Waiter terminals, Customer apps, Kitchen Display Systems (KDS), and Driver logistics across commercial franchises in Qatar.
- **Engineered Document Scanner & Intelligent OCR Extraction Engine:** Built a mobile document processing pipeline using `google_mlkit_document_scanner` and `google_mlkit_text_recognition` with multi-stage Named Entity Recognition (NER) to automatically extract customer names, phone formats, multi-line street addresses, building/suite numbers, and receipts from physical scans, cross-referencing and de-duplicating records against Cloud Firestore in real time.
- **Engineered Food Aggregator Ingestion Middleware:** Built API integration pipelines and automated order normalizers for Qatar's major food delivery networks: **Talabat**, **Snoonu**, **Rafeeq**, and **Keeta**.
- **Engineered 3-Tier Offline-First Sync Engine:** Designed decoupled SQLite/Drift databases ensuring 100% data integrity and zero transaction loss during network outages across POS, inventory, and attendance records.
- **Built Autonomous Trilingual Conversational AI (Zayka Bot):** Developed an AI ordering engine with Node.js, Express, and Google Gemini with strict schema enforcement (`responseSchema`), processing complex natural orders in Gulf Arabic, English, and Romanized Urdu with cart state machines and MyFatoorah payment integration.
- **Engineered Headless WhatsApp OTP Microservice:** Deployed a standalone Baileys daemon on OCI Compute with custom socket lifecycle management, eliminating third-party SMS costs (saving 27,000 QAR annually) with 99.9% uptime.
- **Optimized Cloud Unit Economics:** Re-architected data pipelines on Firebase and Gemini to handle 1,190+ daily orders per client at an ultra-lean baseline infrastructure OPEX of ~5 QAR/month (~$1.37/mo).

### **Celetel Technologies Pvt Ltd** — India

**Python Backend & Cloud Systems Engineer** | _June 2022 – Oct 2022_

- **Developed High-Throughput Microservices:** Built RESTful API endpoints and data processing microservices using Python to ingest high-volume telecommunication data streams.
- **Optimized Database Performance:** Refactored PostgreSQL indexing strategies and query execution plans, reducing peak-traffic API latency by 35%.
- **Containerized Deployments:** Packaged microservices into Docker containers with automated test suites for reliable staging-to-production releases.

### **IngridTech Pvt Ltd** — India

**Full-Stack & Mobile Software Engineering Intern** | _June 2020 – Sept 2021_

- **Delivered Custom Applications:** Built mobile apps and CRM modules using Flutter cross-platform frameworks and Python backends.
- **Engineered Cyber-Resilient DRM Security:** Built an anti-piracy DRM security engine incorporating AES-256 client-side encryption, watermarking, and secure offline media rendering.

---

## FEATURED AI & PRODUCTION MACHINE LEARNING PROJECTS

### **AIDeen — Domain-Specific Canonical RAG Engine with Hallucination Prevention**

_Tech Stack: Flutter, llama.cpp, Local GGUF Inference, Hybrid RAG, SQLite/Drift, Dart FFI_

- **Architected Canonical Quran & Hadith RAG Grounding Pipeline:** Engineered a privacy-first, domain-specific Hybrid RAG architecture indexing verified Quranic texts and Hadith packs into local vector stores, grounding model generation strictly on authoritative sources to eliminate theological hallucination.
- **Multi-Madhhab Comparative Reasoning Engine:** Designed a structured reasoning pipeline dynamically analyzing and contrasting legal rulings across Islamic jurisprudential schools (Hanafi, Maliki, Shafi'i, Hanbali) while preventing false consensus assertions.
- **Engineered Evidence Density Assessor & Epistemic Humility Gate:** Designed an evidence scorer (`HIGH`, `MEDIUM`, `LOW`, `NO_RELIABLE_EVIDENCE`) that automatically triggers refusal fallback protocols when verifiable canonical evidence is absent.
- **Built Private Web Search & Dynamic Knowledge Tool-Calling:** Engineered client-side search routing and automated tool-calling functions enabling the AI agent to query verified external web endpoints and scholarly knowledge in real time with zero telemetry leakage.
- **Automated AI Benchmark Evaluation Suite (`IslamicEvaluationRunner`):** Developed an empirical evaluation suite measuring LLM outputs across anchor retrieval density, citation exactness, and latency to generate quantitative accuracy scorecards.

### **Private Tavern — On-Device Edge AI, Dynamic Mini-RAG & Neural Voice Engine**

_Tech Stack: Flutter, Swift, CoreML, Apple Neural Engine, Metal GPU, llamadart, llama.cpp, FluidAudio, Drift SQLite_

- **Architected 100% Private, On-Device AI Inference:** Deployed local quantized GGUF models on mobile hardware using embedded `llama.cpp` with Apple Silicon Metal GPU acceleration and `q8_0` KV cache quantization, slashing mobile RAM usage by 50%.
- **Built Dynamic Long-Term Memory & Mini-RAG (`StoryKnowledge`):** Developed an autonomous propositional fact extractor categorizing knowledge across 8 living-state domains (characters, relationships, world state, inventory) to eliminate context amnesia in long dialogues.
- **Engineered Two-Stage Token Compactor:** Implemented automated narrative summarization passes to compress accumulated facts exceeding context token limits into dense, loss-free canonical memories.
- **Built Swift CoreML Streaming Neural Voice (`PocketTTS`):** Developed an Apple Neural Engine (ANE) streaming TTS engine with progressive token accumulation (`SpeechChunkAccumulator`), hardware `Mutex` locks to prevent ANE concurrency throttling, and iOS memory pressure hooks (`didHaveMemoryPressure`).

---

## EDUCATION & TECHNICAL CERTIFICATIONS

**Bachelor of Technology in Computer Science & Engineering (B.Tech)**  
_SSS Institute of Technology (Graduated 2022)_

**Certifications:**

- **IBM Certified AI Developer** (2025)
- **Oracle Cloud Infrastructure (OCI) Architect Associate** (2024)
- **Cisco Cybersecurity & Network Defense** (2023)

---

## LANGUAGES & LOCATION

- **Languages:** English (Fluent / Professional), Arabic (Gulf Arabic NLP & Dialectal Understanding), Hindi/Urdu (Fluent)
- **Location & Status:** Resident in Doha, Qatar (Valid QID Holder, Immediate Availability)
