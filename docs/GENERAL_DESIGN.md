# LifeAlbum General Design

**Document purpose:** Partner-level overview of the product, system design, implementation stages, and development priorities.  
**Product status:** Concept definition.  
**Detailed reference:** `LAYERED_DESIGN.md` contains the extended architecture and risk analysis.

## 1. Vision

LifeAlbum is a private, lifelong system for preserving the evidence of a person's life and, with explicit consent, turning that evidence into an interactive digital representation of the person.

The product creates value in two layers:

1. **Life Archive:** Collect and preserve photos, videos, audio, scanned documents, writing, and other digital materials.
2. **Digital Person:** Use the archive to provide source-grounded memory, storytelling, conversation, and an optional personalized voice or visual presence.

LifeAlbum is intended to be useful while the owner is alive. It can help organize memories, create memoirs, share selected stories, and record missing context. A future legacy experience is built from material the owner had the opportunity to review and control.

## 2. Product Goals

- Give individuals durable ownership and control of their life materials.
- Preserve original files independently from replaceable AI-generated information.
- Turn disconnected files into a timeline of people, places, events, relationships, and stories.
- Use Leither File-type MiMei as the authoritative versioned storage layer, with IPFS-compatible content distribution underneath it.
- Allow optional cloud services without requiring permanent cloud custody.
- Ground Digital Person responses in attributable source material.
- Clearly distinguish recorded, confirmed, inferred, and generated content.
- Support consent, selective sharing, trusteeship, export, and long-term preservation.

## 3. Design Principles

### Local-first ownership

The archive remains useful on owner-controlled devices. Leither nodes provide File-type MiMei storage, versions, distributed retrieval, and approved replicas; cloud infrastructure may provide optional provider nodes, remote access, and computation.

### Originals are authoritative

Original media and documents are preserved unchanged. OCR, transcripts, summaries, thumbnails, embeddings, and other AI outputs are replaceable derivatives.

### Provenance before personality

Important claims remain linked to their sources. A convincing but inaccurate digital personality is not acceptable.

### Consent throughout the system

Storage does not automatically authorize sharing, model training, voice cloning, likeness generation, or posthumous use. Each purpose may require a separate policy.

### Portability and longevity

The owner can export original files and documented metadata without depending permanently on LifeAlbum, a particular storage provider, or a particular AI model.

## 4. System Overview

```text
User Experiences
Archive | Timeline | Search | Stories | Conversation | Legacy Portal
                              |
Layer 2 — Digital Person
Memory | Identity | Expression | Personal Adapter | Voice/Avatar | Policy
                              |
Layer 1 — Life Archive
Ingestion | Originals | Metadata | Events | Relationships | AI Derivatives
                              |
Leither File-Type MiMei Storage
JSON Object Tree | Encrypted Files | Versions | Providers | Retrieval
                              |
Trust Foundation
Identity | Encryption | Consent | Permissions | Provenance | Audit | Trustee
```

The trust foundation applies to every layer. Permission checks occur before private material is retrieved for an AI model, not only before the final answer is shown.

## 5. Layer 1: Life Archive

### Sources

LifeAlbum can acquire material from phones, cameras, scanners, computers, removable media, existing cloud services, and approved family contributors.

### Logical storage areas

1. **Original Vault:** Unchanged imported bytes, provenance, integrity information, ownership, and retention policy.
2. **Organized Life Library:** People, places, events, periods, relationships, captions, collections, stories, and confirmed facts.
3. **Machine-Readable Index:** OCR, transcripts, thumbnails, embeddings, face clusters, summaries, and other replaceable AI results.

If the Machine-Readable Index is lost, it can be rebuilt from the Original Vault and confirmed library metadata.

### Main workflow

1. Capture or import an item.
2. Check integrity and identify duplicates.
3. Encrypt the item before distributed storage.
4. Store the encrypted object in the user's File-type MiMei directory tree.
5. Store permissions, provenance, and key references as JSON objects and commit them with the content in one MiMei backup.
6. Generate viewing copies and AI derivatives.
7. Suggest people, dates, places, events, and descriptions.
8. Let the owner or an authorized contributor confirm or correct suggestions.
9. Make the item available through search, timeline, relationships, and stories.

### Distributed storage assumptions

IPFS content addressing does not provide privacy by itself. Private material is encrypted before storage. Sensitive manifests and keys are not made publicly discoverable.

Storage policies define the required number and location of replicas. LifeAlbum can remove approved replicas, unpin content, and destroy encryption keys, but it cannot guarantee deletion from an uncontrolled node that previously copied data. Encryption and key revocation are therefore essential.

## 6. Layer 2: Digital Person

The Digital Person is not one opaque model. It combines several controlled components:

- **Personal memory:** Retrieves permitted events, stories, documents, photographs, and recordings.
- **Identity model:** Represents confirmed biography, relationships, roles, values, preferences, and changes over time.
- **Expression model:** Represents vocabulary, tone, humor, explanation, and storytelling patterns.
- **Behavior policy:** Defines audiences, restricted subjects, uncertainty, advice, and legacy behavior.
- **Optional presence:** Provides separately authorized voice and visual representation.

Responses should identify whether information is:

- **Recorded:** Directly contained in a source created or approved by the person.
- **Confirmed:** Accepted as fact by the owner or authorized steward.
- **Inferred:** Suggested by evidence but not explicitly confirmed.
- **Generated:** Newly produced in the person's modeled style.
- **Unknown or disputed:** Unsupported or contradicted by available material.

## 7. Personal AI Model

The recommended design uses a capable general LLM as the core:

```text
Digital Person = General LLM
               + Permission-filtered personal memory
               + Structured identity and life context
               + Behavior and safety policy
               + Optional personal fine-tune
               + Optional voice and visual models
```

### Retrieval versus fine-tuning

Personal facts, memories, documents, and changing information belong in the retrieval system. They must remain correctable, citable, permission-controlled, and removable.

Fine-tuning is primarily used for stable expression and behavior: writing style, vocabulary, storytelling, humor, response structure, and interaction preferences. The first production version should use retrieval and structured identity without requiring a personal fine-tune.

### VIP Personal AI appliance

VIP customers may receive a managed local appliance with substantial AI compute, potentially two NVIDIA H100-class GPUs. It is an upgrade from a remotely served general model core.

The appliance can:

- Run a capable open-weight model locally.
- Keep private context and conversations inside the customer's environment.
- Train and serve a private LoRA, QLoRA, or comparable personal adapter.
- Perform local OCR, transcription, media understanding, embedding, and indexing.
- Serve approved household devices without sending private context to an external model provider.
- Maintain rollback points as the personal model evolves.

It is not intended to train a foundation model from scratch. Its purpose is private inference, parameter-efficient personalization, intensive archive processing, and independence from external AI services.

The portable **Personal AI Package** includes the base-model reference, private adapter, identity and behavior profiles, retrieval indexes, authorized voice or visual models, training manifests, consent records, evaluations, and rollback points.

## 8. Personal-Model Training Process

1. Select and evaluate a suitable general base model.
2. Connect permission-filtered retrieval from the Life Archive.
3. Add confirmed identity, relationships, values, and time periods.
4. Curate approved writing, transcripts, stories, and interview responses.
5. Train a private personal adapter.
6. Let the owner compare responses and express preferences.
7. Evaluate fidelity, grounding, uncertainty, privacy leakage, and inappropriate behavior.
8. Release an owner-approved model version with rollback support.
9. Add voice or visual presence only under separate consent.

New memories become available through retrieval after indexing. Personal fine-tuning happens at deliberate versioned milestones rather than after every upload.

## 9. Identity, Consent, and Legacy

The system recognizes at least four human roles:

- **Owner:** The person whose life is archived and modeled.
- **Contributor:** A person allowed to add or describe selected material.
- **Viewer:** A person allowed to access selected collections or experiences.
- **Trustee:** A person authorized to administer specified decisions after incapacity or death.

The owner can control which material may be stored, shared, used for retrieval, used for fine-tuning, reproduced as voice or likeness, or used after death.

Possible lifecycle states include owner-controlled, temporarily delegated, incapacity administration, posthumous transition, trustee-managed legacy, read-only memorial, and scheduled archival or cryptographic destruction.

## 10. Security Baseline

- Encrypt private content before distributed storage.
- Separate encrypted media objects from private searchable metadata.
- Use strong identities for owners, devices, contributors, viewers, and trustees.
- Design key recovery without silently granting the service operator universal access.
- Filter permissions before retrieval into the model.
- Audit access, sharing, consent changes, exports, and model training.
- Disclose clearly that Digital Person output is generated.
- Apply additional authorization and abuse controls to voice and likeness generation.
- Support complete export, model rollback, access revocation, and succession.

## 11. Implementation Stages

### Stage 0 — Product and trust foundation

Define the life data model, ownership, consent, provenance, encryption, key recovery, Leither/IPFS storage contract, and export format.

### Stage 1 — Private distributed archive

Deliver ingestion, integrity checking, duplicate detection, encrypted distributed storage, replica health, basic organization, viewing, and export.

### Stage 2 — Semantic life library

Add OCR, transcription, timeline, events, people, places, relationships, semantic search, provenance, and correction workflows.

### Stage 3 — Grounded memory companion

Connect a general LLM through permission-filtered retrieval. Provide source-linked answers, guided interviews, identity profiles, and story assistance.

### Stage 4 — Personal expression

Add curated style data, optional personal adapters, owner preference evaluation, contextual personas, rollback, and the VIP appliance workflow.

### Stage 5 — Voice, presence, and legacy

Add separately consented voice or visual presence, trusteeship, legacy instructions, posthumous transitions, and long-term preservation procedures.

### Stage 6 — Family and ecosystem expansion

Support separately controlled family archives, shared events, storage providers, professional digitization, and documented extension interfaces.

## 12. Development Priorities

The storage implementation is defined in [LEITHER_AND_MIMEI.md](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md) and `LIFEDRIVE_DESIGN.md`. Development should advance through coordinated workstreams:

- **Product:** Owner, contributor, viewer, and trustee journeys.
- **Archive:** Stable identifiers, manifests, life entities, versioning, and export.
- **Storage:** Encryption, replication, offline behavior, node loss, and recovery.
- **Media intelligence:** OCR, transcription, visual understanding, confidence, and correction.
- **Personal AI:** Retrieval, identity, evaluation, fine-tuning, voice, and model portability.
- **Trust:** Threat modeling, identity, consent, key recovery, audit, and abuse handling.
- **Operations:** Integrity drills, migrations, model versioning, hardware support, and long-term stewardship.

## 13. Success Measures

- Original-file integrity and successful archive recovery.
- Compliance with replica policy and complete export success.
- Provenance coverage and owner correction rates.
- Time required to find a known memory.
- Source-supported Digital Person answer rate.
- Unsupported-claim and privacy-leakage rate.
- Owner-rated fidelity of meaning and expression.
- Correct uncertainty, refusal, revocation, and trustee behavior.

## 14. Recommended First Product

The recommended first product is a **private distributed life archive with semantic organization and source-grounded conversation**.

It should create immediate value and collect corrected, consented material for future personalization. Voice, photorealistic presence, and posthumous simulation should follow only after storage, provenance, permissions, and grounded conversation are proven reliable.

The initial Digital Person is therefore best understood as a **general LLM operating over a private personal memory and identity system**. Fine-tuning is an optional expression layer, while the archive remains the source of truth.
