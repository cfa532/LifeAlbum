# LifeAlbum Layered Design

**Status:** Initial product and architecture direction  
**Purpose:** Define the big picture, implementation stages, and development plan for LifeAlbum.  
**Scope:** Conceptual design only. Detailed technical specifications will be created as individual stages begin.

## 1. Product Vision

LifeAlbum is a private, lifelong memory system that preserves the evidence of a person's life and, with appropriate consent, turns that evidence into an interactive digital representation of that person.

The product has two primary layers:

1. **Life Archive:** Collect, preserve, organize, understand, and share a person's photos, videos, audio, scanned documents, writing, and other digital materials.
2. **Digital Person:** Use the archive to create a source-grounded model of the person's memories, identity, communication style, knowledge, values, and—optionally—voice and visual presence.

LifeAlbum should be useful throughout a person's life, not only as a posthumous memorial. While the owner is alive, it can serve as a private archive, memory assistant, storytelling tool, and guided memoir system. The owner can correct facts, explain undocumented events, and deliberately shape what a future digital representation may know and do.

## 2. Product Goals

LifeAlbum should:

- Give the individual durable ownership and control of their life materials.
- Preserve original files independently from replaceable AI-generated metadata.
- Turn disconnected files into an understandable timeline of people, places, events, relationships, and stories.
- Support local-first storage through Leither serving nodes and distributed replication through an IPFS-based system.
- Allow optional cloud services without making cloud custody mandatory.
- Produce answers and stories grounded in attributable source material.
- Clearly distinguish recorded facts, system inferences, and newly generated responses.
- Support informed consent, selective sharing, delegated stewardship, and end-of-life instructions.
- Remain portable so the owner can export the archive without depending permanently on LifeAlbum.

## 3. Explicit Non-Goals

At least during the initial stages, LifeAlbum is not intended to:

- Claim that a digital representation is conscious or is the original person.
- Reconstruct unknown memories or present plausible inventions as facts.
- Put unencrypted personal files or sensitive metadata on a public distributed network.
- Train a new foundation model separately for every user.
- Make a photorealistic avatar the first or primary product experience.
- Make all content visible to every family member merely because it is stored in one archive.
- Guarantee deletion of unencrypted material once it has been published to an uncontrolled peer-to-peer network.

## 4. Guiding Principles

### 4.1 Local-first ownership

The archive should continue to function on the owner's devices even when cloud services are unavailable. Leither nodes are treated as the primary distributed storage and serving mechanism. Cloud infrastructure may provide optional backup, intensive computation, and remote access.

### 4.2 Originals are authoritative; derivatives are replaceable

Original photos, videos, recordings, and scans are preserved unchanged. Thumbnails, transcodes, OCR text, transcripts, embeddings, face detections, summaries, and other AI outputs are derived assets that can be regenerated.

### 4.3 Provenance before personality

Every important memory or assertion should retain a connection to its source. A persuasive digital personality built on uncertain or unattributed material would be a product failure.

### 4.4 Consent is part of the data model

Consent affects storage, model use, sharing, voice synthesis, likeness generation, and posthumous access. It cannot be represented by a single account-level checkbox.

### 4.5 The model must express uncertainty

The digital person should say when information is missing, inferred, disputed, private, or outside its permitted scope.

### 4.6 Portability and longevity

Common media formats, documented metadata formats, routine integrity checking, and complete export are essential because a person's archive may need to last for many decades.

## 5. Big-Picture Architecture

The two product layers are supported by a trust foundation and exposed through user experiences:

```text
Experiences
  Archive browser | Timeline | Search | Story studio | Conversation | Legacy portal
                                      |
Layer 2: Digital Person
  Grounded memory | Identity | Expression | Optional fine-tune | Voice/avatar | Policy
                                      |
Layer 1: Life Archive
  Ingestion | Originals | Metadata | Timeline | Relationships | Searchable derivatives
                                      |
Leither / Distributed Storage
  Encrypted objects | IPFS content identifiers | Replication | Availability | Retrieval
                                      |
Trust Foundation
  Identity | Encryption keys | Consent | Permissions | Provenance | Audit | Stewardship
```

The trust foundation crosses every layer. No storage, AI, or user-interface decision should bypass it.

## 6. Layer 1: Life Archive

### 6.1 Responsibilities

The Life Archive is responsible for:

- Acquiring materials from phones, cameras, scanners, computers, removable media, and existing online services.
- Preserving original files and detecting exact or likely duplicates.
- Extracting technical and semantic metadata.
- Organizing materials into people, places, events, periods, collections, and stories.
- Supporting private search and controlled sharing.
- Monitoring integrity and maintaining enough replicas for long-term availability.
- Providing stable, attributable material to the Digital Person layer.

### 6.2 Logical storage areas

The archive has three distinct logical areas:

1. **Original Vault**
   - Original imported bytes.
   - Import source and timestamp.
   - Integrity checksum and content identifier.
   - Ownership, visibility, retention, and consent records.

2. **Organized Life Library**
   - People, places, events, relationships, collections, and stories.
   - Confirmed and corrected dates, names, captions, and descriptions.
   - Links between records and their original sources.
   - Sharing policies and family contributions.

3. **Machine-Readable Index**
   - Thumbnails and viewing copies.
   - OCR and document structure.
   - Audio and video transcripts.
   - Visual labels, face clusters, and location suggestions.
   - Embeddings, summaries, and retrieval indexes.

Loss of the Machine-Readable Index must not compromise the Original Vault. It should be possible to regenerate the index from the originals and confirmed library metadata.

### 6.3 Ingestion flow

An imported item follows this conceptual process:

1. Capture or import the material.
2. Calculate integrity information and check for duplicates.
3. Encrypt the content before distributed storage.
4. Store and replicate the encrypted object through Leither/IPFS.
5. Record a private manifest containing its content identifier, encryption reference, provenance, and permissions.
6. Generate replaceable viewing and AI derivatives.
7. Suggest dates, people, places, events, and descriptive metadata.
8. Allow the owner or an authorized contributor to confirm or correct suggestions.
9. Make the item discoverable through search, timeline, relationships, and stories.

### 6.4 Core life model

The principal concepts should include:

- **Person:** The owner or another person represented in the archive.
- **Asset:** A photo, video, audio recording, document, message, or other original item.
- **Event:** A bounded occurrence such as a birthday, trip, graduation, meeting, or family gathering.
- **Period:** A longer phase such as childhood, employment, residence, or a relationship.
- **Place:** A physical or meaningful location.
- **Relationship:** A connection between people, events, places, organizations, or assets.
- **Story:** A human-authored or AI-assisted narrative supported by selected sources.
- **Assertion:** A fact or interpretation, together with its source, confidence, author, and confirmation status.
- **Policy:** Rules governing visibility, model use, sharing, retention, and stewardship.

The distinction between an asset and an assertion is important. A photograph is evidence; a caption identifying its location is an assertion that may be confirmed, inferred, corrected, or disputed.

## 7. Leither, MiMei, and Distributed Storage

Leither is the authoritative versioned storage and distribution platform, not merely an IPFS serving node. LifeDrive stores all durable data in File-type MiMei. JSON files represent application objects, encrypted files carry binary payloads, and directory nesting represents parent-child relationships. The detailed contract is defined in [LEITHER_AND_MIMEI.md](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md) and `LIFEDRIVE_DESIGN.md`.

### 7.1 Intended role

Leither nodes provide:

- Stable MiMei identities whose committed versions point to immutable content trees.
- Local File-type storage close to the owner.
- JSON object trees that can be exported and recovered without a database engine.
- Content-addressed block retrieval through the underlying IPFS-compatible layer.
- Replication across the owner's or family's approved nodes.
- Availability without dependence on a single central service.
- A foundation for optional community or commercial storage providers.

The MiMei database type is not used for LifeDrive or authoritative LifeAlbum data. Search databases and indexes may exist only as disposable, rebuildable caches.

### 7.2 Privacy model

IPFS content addressing does not itself provide privacy. LifeDrive encrypts private payloads before they become distributed blocks. Sensitive object JSON is encrypted or placed in an encrypted metadata envelope. Physical paths use opaque object IDs; human-visible names and private metadata are recovered only after authorization.

Sensitive metadata—names, relationships, dates, locations, permissions, and decryption references—should not be publicly discoverable merely because the media is stored through IPFS.

### 7.3 Replication and availability

The archive should define storage policies rather than assuming that publication equals preservation. Policies can specify:

- Required number and type of replicas.
- Whether at least one replica must be geographically remote.
- Which Leither nodes or cloud providers may hold a replica.
- Desired availability for originals versus replaceable derivatives.
- Health-check frequency and repair behavior when replicas disappear.

### 7.4 Deletion and revocation

Distributed deletion requires careful wording. LifeAlbum can remove authorized replicas, unpin content, delete manifests, and destroy encryption keys, but it cannot promise removal from an uncontrolled node that previously copied the bytes. Encryption-before-distribution and key revocation are therefore central to practical privacy.

## 8. Layer 2: Digital Person

The Digital Person should be assembled from cooperating subsystems rather than represented as a single opaque model.

### 8.1 Personal memory

Retrieves relevant source material, confirmed assertions, events, stories, and quotations. Memory retrieval should obey the requesting user's permissions before content is supplied to an AI model.

### 8.2 Identity model

Represents relatively stable and explicitly reviewable information:

- Biography and life periods.
- Family and social relationships.
- Skills, roles, interests, and preferences.
- Values and beliefs, including changes over time.
- Important experiences and the person's own interpretation of them.
- Topics on which the person has or has not expressed a view.

The identity model should allow historical variation. A person's view at age 25 may differ from their view at age 65; the system should not flatten both into one timeless personality.

### 8.3 Expression model

Controls how the digital person communicates, including vocabulary, rhythm, humor, typical explanations, language choice, and storytelling patterns. Expression may be guided initially through selected examples and instructions, and later through an optional personal fine-tune.

### 8.4 Presence model

Provides optional voice synthesis, portraits, or an animated representation. Voice and likeness require separate consent and access policies because they create impersonation risks beyond text generation.

### 8.5 Behavior and policy engine

Determines what the digital person is allowed to do. Examples include:

- Which audiences may ask about particular life periods.
- Whether it may speculate or only quote recorded views.
- Whether it may offer advice in the person's style.
- Which secrets expire, remain restricted, or transfer to a trustee.
- Whether it may initiate interactions or only respond.
- Whether posthumous conversations may be retained.

### 8.6 Response classification

The experience should label or otherwise make clear whether content is:

- **Recorded:** Directly present in a source created or approved by the person.
- **Confirmed:** Accepted by the owner or an authorized steward as fact.
- **Inferred:** Derived from available evidence but not explicitly confirmed.
- **Generated:** A new response created by the system in the person's modeled style.
- **Unknown or disputed:** Unsupported or contradicted by the archive.

## 9. Personal LLM and Fine-Tuning Strategy

### 9.1 Can a general LLM be used as the core?

Yes. This is the recommended design.

A capable general LLM supplies language understanding, reasoning, conversation, and broad world knowledge. LifeAlbum then personalizes it with four layers:

1. **Private retrieval:** Relevant memories and source passages are selected from the Life Archive for each request.
2. **Structured identity context:** Confirmed biography, relationships, values, time period, audience, and current permissions shape the response.
3. **Behavior instructions:** Rules define tone, uncertainty, citation, privacy, and prohibited forms of impersonation.
4. **Optional personal fine-tune:** Approved examples adapt expression, conversational habits, or recurring behavior.

Conceptually:

```text
Digital Person = General LLM
               + Permission-filtered memory retrieval
               + Structured identity and current life context
               + Behavior and safety policy
               + Optional personal fine-tune
               + Optional voice and visual models
```

### 9.2 What belongs in retrieval versus fine-tuning?

**Retrieval is the correct place for:**

- Names, dates, places, and relationships.
- Specific memories and life events.
- Letters, journal entries, recordings, and document contents.
- Information that changes, may be corrected, or has access restrictions.
- Material that must be quoted or cited accurately.

**Fine-tuning is best suited for:**

- Writing and conversational style.
- Preferred vocabulary and response structure.
- Storytelling patterns and humor.
- Stable interaction habits demonstrated across many approved examples.
- Reliable compliance with a specialized response format or behavior.

Personal facts should generally not be stored only in model weights. Weights are difficult to inspect, correct, selectively hide, cite, or delete. A hybrid system keeps factual memory explicit while allowing a fine-tune to improve resemblance and consistency.

### 9.3 Fine-tuning options

The implementation can support different approaches depending on privacy, cost, and deployment needs:

- **No fine-tune:** Use retrieval, a structured persona, and selected style examples. This should be the first production approach.
- **Provider-hosted fine-tune:** Fine-tune a supported general model through a trusted service under explicit data-use terms.
- **Personal adapter:** Train a small parameter-efficient adapter for an open model. The base model is shared while the adapter is private to the individual.
- **Local fine-tune:** Train and run an open model or adapter on user-controlled hardware when Leither-class devices become capable enough, possibly with temporary private compute assistance.

A per-person adapter is more manageable than storing a full copy of a large model for each individual. The adapter, training dataset, evaluations, and model version should be treated as sensitive derived assets with the same ownership protections as the archive.

### 9.4 Preparing personal training data

Raw archive files should not be sent directly into an unsupervised fine-tuning process. A controlled preparation pipeline should:

1. Identify material eligible for model use under current consent.
2. Extract candidate writing, speech, question-and-answer, and storytelling examples.
3. Remove third-party secrets and content outside the intended audience.
4. Link every example to its source and consent record.
5. Separate stylistic examples from factual memory.
6. Let the owner review or approve high-impact training collections.
7. Preserve a versioned training manifest.
8. Evaluate the resulting model for resemblance, factual grounding, privacy leakage, and inappropriate certainty.

### 9.5 Updating the Digital Person

New memories should be immediately available through retrieval after indexing. Fine-tuning should occur only at deliberate versioned milestones. This prevents every new upload from causing an expensive or unpredictable model change.

Each released personal-model version should record:

- Base model and version.
- Personal adapter or fine-tune version.
- Approved training-manifest version.
- Identity-profile version.
- Evaluation results.
- Creation date and permitted deployment locations.

### 9.6 VIP Personal AI appliance

LifeAlbum may offer VIP customers a managed local appliance with substantial private AI compute, potentially including two NVIDIA H100-class GPUs. This is a premium upgrade from using a remotely served general LLM core.

The appliance should be positioned as a **private personal-model training and serving node**, not as a machine that creates a new foundation model from scratch. It can:

- Run a capable open-weight general LLM locally.
- Keep retrieved memories, identity context, prompts, and generated conversations inside the customer's environment.
- Train and serve a private LoRA, QLoRA, or comparable parameter-efficient personal adapter.
- Rebuild personal adapters at deliberate milestones as approved training material grows.
- Perform local embedding, OCR, transcription, media understanding, and retrieval-index generation.
- Serve the Digital Person to approved household devices without sending private context to an external model provider.
- Optionally use approved cloud compute for exceptional workloads while keeping the archive and personal adapter under customer control.

Two H100-class GPUs provide enough memory and compute for parameter-efficient fine-tuning of substantial open models, including models in the general range appropriate for high-quality local conversation. Exact model size, precision, context length, and training batch size must be selected together. Large models may require quantization or distributed execution, while smaller models allow faster iteration and more conversational concurrency.

This appliance does not remove the distinction between memory and model weights. The personal archive remains the factual source of truth, and the fine-tuned adapter primarily improves expression, preferences, and stable interaction behavior.

The VIP appliance should maintain a versioned **Personal AI Package** containing:

- The selected base-model reference and license.
- The private personal adapter.
- Structured identity and behavior profiles.
- Retrieval indexes and their archive-manifest versions.
- Voice and visual models when separately authorized.
- Training manifests, consent records, evaluations, and rollback points.
- Encryption keys or references governed by the customer's recovery policy.

The appliance itself should be integrated with the customer's Leither storage environment but should remain a distinct compute role. Storage nodes preserve and distribute encrypted assets; the Personal AI appliance processes authorized assets and serves the model.

### 9.7 Personal-model training ladder

Training a Digital Person should progress through increasingly personalized levels:

1. **General core:** Run the selected base model with LifeAlbum's grounding and safety behavior.
2. **Memory connection:** Connect permission-filtered retrieval from the Life Archive.
3. **Identity configuration:** Add confirmed biography, relationships, values, life periods, and audience policies.
4. **Style adaptation:** Train a private adapter from approved writing, speech transcripts, stories, and interview responses.
5. **Owner preference alignment:** Let the owner compare responses and teach the system which answer sounds more faithful or appropriate.
6. **Contextual personas:** Where desired, create controlled variations for different ages, roles, languages, or audiences without mixing their permissions.
7. **Optional presence:** Add separately governed voice and visual models.

The owner should approve each released personal-model version. More training is not automatically better: duplicated, low-quality, contradictory, or unconsented material can reduce fidelity and increase privacy risk.

## 10. Principal User Experiences

### 10.1 Owner archive

The owner imports, searches, organizes, annotates, and shares life materials. The system suggests connections but makes uncertainty and correction controls visible.

### 10.2 Guided life capture

LifeAlbum identifies gaps and asks optional questions such as who appears in an old photograph, why an event mattered, or how a belief changed. Answers become owner-approved sources rather than hidden model state.

### 10.3 Story studio

The owner or family assembles albums, memoir chapters, documentaries, timelines, and narrated stories. AI assists while preserving links to original materials.

### 10.4 Conversational memory

An authorized user asks questions and receives answers grounded in the archive. The user can inspect supporting sources and see whether the answer is recorded, inferred, or generated.

### 10.5 Digital legacy portal

After a defined event such as death or incapacity, a trustee-managed experience applies the owner's legacy instructions. It may expose an archive, curated stories, a limited conversational representation, or no interactive model at all.

## 11. Identity, Consent, and Stewardship

### 11.1 Roles

The initial model should recognize at least:

- **Owner:** The person whose life is being archived and modeled.
- **Contributor:** A person allowed to add or describe selected materials.
- **Viewer:** A person allowed to access selected collections or experiences.
- **Trustee:** A person authorized to administer specified decisions after incapacity or death.
- **Service operator:** An infrastructure provider with narrowly defined technical access.

### 11.2 Consent dimensions

Consent should be expressible by material, person, audience, purpose, and time. Storing a recording does not automatically authorize:

- Using it for fine-tuning.
- Cloning the speaker's voice.
- Showing it to family members.
- Using it after death.
- Allowing it to influence generated advice.

### 11.3 Legacy state transitions

The archive should support explicit states such as:

- Active and owner-controlled.
- Temporarily delegated.
- Incapacity administration.
- Posthumous transition pending verification.
- Trustee-managed legacy.
- Read-only memorial.
- Scheduled archival or cryptographic destruction.

Transition rules and recovery mechanisms will require later legal and jurisdiction-specific design.

## 12. Security and Safety Baseline

The following are architectural requirements:

- Client-side or trusted-node encryption before distributed storage.
- Separation between encrypted media objects and private searchable metadata.
- Strong user, device, contributor, and trustee identity.
- Key recovery that does not silently give the service operator universal access.
- Permission checks before retrieval, not only before final display.
- Audit history for access, sharing, consent changes, exports, and model training.
- Protection against a conversational model revealing restricted retrieved context.
- Visible disclosure that the Digital Person is generated.
- Rate limits and authorization controls for voice and likeness generation.
- Export, revocation, and succession processes that remain usable by nontechnical families.

## 13. Staged Implementation

The sequence prioritizes a trustworthy archive before a convincing simulation.

### Stage 0: Product and trust foundation

**Goal:** Establish the product's boundaries and the information model.

**Deliverables:**

- Product vocabulary and core life entities.
- Ownership, consent, audience, and trustee model.
- Original-versus-derived data rules.
- Initial encryption, identity, key recovery, and threat model.
- Leither/IPFS storage contract and private-manifest design.
- Portable archive/export format.

**Exit condition:** A sample life can be represented end to end on paper without ambiguous ownership, source, or permission semantics.

### Stage 1: Private distributed archive

**Goal:** Reliably ingest, preserve, retrieve, and export original materials.

**Deliverables:**

- Initial owner and device onboarding.
- Photo, video, audio, and document import.
- Original-file integrity checking and duplicate detection.
- Encryption and Leither/IPFS-backed storage.
- Replica-health monitoring and recovery.
- Basic collections, metadata editing, viewing, and complete export.

**Exit condition:** An owner can entrust a meaningful archive to the system, recover it from approved replicas, and export it independently.

### Stage 2: Semantic life library

**Goal:** Turn stored files into an understandable and searchable life record.

**Deliverables:**

- OCR, transcription, thumbnails, and media derivatives.
- Timeline and event grouping.
- People, face clusters, places, relationships, and periods.
- Full-text and semantic search.
- Assertion provenance, confidence, confirmation, and correction.
- Contributor workflow with scoped permissions.

**Exit condition:** The owner can find important material by meaning, event, person, place, or time and can correct how the system understands it.

### Stage 3: Grounded memory companion

**Goal:** Provide useful conversational access without pretending to be the person.

**Deliverables:**

- Permission-filtered retrieval for a general LLM.
- Answers with source links and confidence labels.
- Structured owner biography and identity profile.
- Guided life interviews and gap identification.
- Story and memoir assistance.
- Evaluation for factual grounding, privacy, and refusal behavior.

**Exit condition:** The system answers supported questions accurately, exposes its evidence, and reliably refuses unsupported or unauthorized requests.

### Stage 4: Personal expression

**Goal:** Allow the system to communicate in an owner-approved personal style.

**Deliverables:**

- Curated style-example collections.
- Persona versions representing different ages or contexts where appropriate.
- Optional adapter or provider-hosted fine-tune.
- VIP Personal AI appliance deployment and private training workflow.
- Side-by-side owner evaluation and approval.
- Clear distinction between recalled content and newly generated speech.
- Rollback to previous personal-model versions.

**Exit condition:** The owner considers the expression recognizable and appropriate, while grounding and privacy remain at least as strong as in Stage 3.

### Stage 5: Voice, presence, and legacy

**Goal:** Add carefully controlled presence and long-term stewardship.

**Deliverables:**

- Separately consented voice model and optional visual representation.
- Trustee appointment, verification, and recovery.
- Legacy instructions and state transitions.
- Audience-specific memorial experiences.
- Controls against deceptive impersonation or unauthorized reproduction.
- Long-duration preservation, migration, and service-continuity procedures.

**Exit condition:** The owner can understand, preview, authorize, restrict, and revoke the complete legacy experience.

### Stage 6: Family and ecosystem expansion

**Goal:** Support connected family histories and third-party extensions without weakening individual ownership.

**Possible deliverables:**

- Linked but separately controlled family archives.
- Shared events with independent copies and permissions.
- Storage-provider and Leither-node ecosystem.
- Documented import, export, and extension interfaces.
- Institutional archives, oral-history projects, and professional digitization services.

This stage should begin only after individual consent and cross-archive privacy behavior are proven.

## 14. Development Plan

Development should proceed through coordinated workstreams. Each implementation stage selects work from all relevant streams rather than postponing security or product design until the end.

### 14.1 Product and experience

- Define the owner, contributor, family, and trustee journeys.
- Design understandable provenance, uncertainty, and generated-content labels.
- Make archive recovery, permission management, and correction approachable to nontechnical users.
- Conduct owner interviews focused on living value as well as legacy value.

### 14.2 Archive and data model

- Specify stable identifiers and versioned manifests.
- Define assets, events, periods, assertions, relationships, stories, and policies.
- Separate original, confirmed, inferred, and generated information.
- Design complete export and re-import from the beginning.

### 14.3 Distributed storage

- Define encryption boundaries and the relationship between CIDs, manifests, and keys.
- Establish replica policies, node trust levels, health monitoring, and repair.
- Design behavior for offline use, node loss, device replacement, and migration.
- Measure storage cost, retrieval speed, and operational reliability across archive sizes.

### 14.4 Media intelligence

- Build replaceable processing for documents, images, audio, and video.
- Preserve model version, confidence, and source region or timestamp for every extracted assertion.
- Provide human correction and batch-review workflows.
- Avoid making face recognition or location inference silently authoritative.

### 14.5 Personal AI

- Start with retrieval and structured identity, not fine-tuning.
- Build evaluation datasets from owner-confirmed questions and sources.
- Add time-aware identity and audience-aware response policies.
- Introduce optional fine-tuning only after grounding and deletion behavior are measurable.
- Keep voice and likeness models independent from the text model and separately permissioned.

### 14.6 Trust, security, and governance

- Develop the threat model alongside Stage 0 architecture.
- Design key recovery, trusteeship, and service-operator limitations.
- Audit every path by which private material can reach a model or another user.
- Establish abuse handling for impersonation, coercion, disputed ownership, and family conflict.
- Obtain legal review before offering posthumous transitions or voice/likeness features in a jurisdiction.

### 14.7 Quality and operations

- Define archive integrity and recovery drills.
- Track provenance coverage and human-confirmation rates.
- Evaluate hallucination, privacy leakage, source faithfulness, and persona drift.
- Version data schemas, derived indexes, prompts, models, adapters, and policies independently.
- Plan migration before any storage or model provider becomes irreplaceable.

### 14.8 Business and deployment tiers

LifeAlbum can support progressively more private and capable service tiers:

1. **Archive tier:** Distributed storage, organization, search, and conventional viewing on customer devices and Leither nodes.
2. **Companion tier:** A general cloud or shared model core with permission-filtered personal retrieval. Private material is processed according to the selected service and privacy policy.
3. **Private AI tier:** Local inference on a customer-controlled compatible device, with cloud fallback only when authorized.
4. **VIP Digital Person tier:** A managed high-performance appliance, potentially using two H100-class GPUs, providing local model serving, personal-adapter training, advanced media processing, and premium lifecycle support.

The VIP offering is not only a hardware sale. Its continuing value comes from secure installation, archive migration, personal-data preparation, owner-guided interviews, model evaluation, adapter versioning, hardware and model upgrades, recovery planning, and long-term stewardship support.

The business model should avoid implying that more expensive compute produces a more authentic person by itself. Fidelity depends primarily on the quality, provenance, consent, and interpretation of the life materials. Premium compute improves privacy, model choice, iteration speed, capacity, and independence from external services.

## 15. Measures of Success

### Archive trust

- Percentage of originals passing integrity checks.
- Percentage of archives meeting their replica policy.
- Successful recovery and full-export rate.
- Percentage of assertions with traceable provenance.

### Organization and usefulness

- Time required to find a known memory.
- Owner correction rate for inferred metadata.
- Coverage of important life periods and relationships.
- Frequency with which owners create, annotate, or share stories.

### Digital Person quality

- Source-supported answer rate.
- Unsupported-claim and privacy-leakage rate.
- Owner-rated fidelity of meaning and expression.
- Correct uncertainty and refusal behavior.
- Percentage of generated responses clearly distinguishable from recorded material.

### Long-term control

- Successful key and account recovery rate.
- Time needed to change an audience or revoke access.
- Portability across nodes, storage providers, and model versions.
- Completion and comprehension rate for legacy instructions.

## 16. Major Risks and Design Responses

| Risk | Design response |
| --- | --- |
| A fluent model invents memories | Retrieve from explicit sources, require provenance, label inference, and support “I do not know.” |
| Private information leaks through the model | Filter before retrieval, isolate audiences, evaluate leakage, and avoid encoding private facts only in weights. |
| Distributed storage exposes personal media | Encrypt before IPFS, keep manifests private, and control keys separately. |
| A family member misuses voice or likeness | Separate consent, strong authorization, audit, visible disclosure, and restricted generation. |
| The archive becomes dependent on one company | Local-first operation, ordinary formats, documented manifests, and complete export. |
| Incorrect metadata becomes accepted history | Treat AI output as an assertion with confidence and provenance; preserve correction history. |
| The digital person freezes one version of the owner | Represent identity and views across time and allow context-specific persona versions. |
| Deletion is promised but cannot be enforced | State distributed-storage limits clearly and rely on encryption and key revocation. |
| Fine-tuning makes facts difficult to correct | Keep factual memory in retrieval; fine-tune primarily for stable expression and behavior. |
| VIP hardware is treated as sufficient for personal fidelity | Sell a managed data, evaluation, and stewardship service around the appliance; make archive quality and owner approval central. |
| Local AI hardware becomes obsolete | Keep the Personal AI Package portable across base models and future compute appliances. |

## 17. Decisions to Make Before Implementation

The highest-priority product decisions are:

1. Whether the first target user is an individual archivist, an entire family, or a professional digitization customer.
2. Which devices perform encryption and metadata extraction in the first release.
3. Whether LifeAlbum controls identity centrally or supports a portable identity rooted in Leither/Web3 credentials.
4. How keys are recovered when the owner loses every device.
5. Which metadata remains local and which may be replicated.
6. What minimum evidence is required before the Digital Person may state something as fact.
7. How third-party consent is handled for conversations, photographs, and shared events.
8. Which legacy state transitions require legal or human verification.
9. Whether the initial AI runs in the cloud, on a trusted Leither node, or through a selectable hybrid model.

## 18. Recommended First Product Boundary

The recommended first product is a **private, distributed life archive with semantic organization and source-grounded conversation**.

It should include the storage and trust foundations needed for a future Digital Person, but it should stop short of presenting itself as a simulation of the owner. This boundary creates immediate value, produces the corrected and consented material required for later personalization, and lets the team validate privacy and provenance before adding higher-risk voice, likeness, or posthumous behavior.

Within this direction, the first Digital Person should be understood as a **general LLM operating over a private personal memory and identity system**. Fine-tuning is an optional expression layer—not the sole container of the person's life.
