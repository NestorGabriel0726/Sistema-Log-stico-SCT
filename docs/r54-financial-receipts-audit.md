# R5.4 — integridade financeira e comprovantes (J05/J06)

Baseline homologada: `8e89d83a2942a69bc8b58f7b41f4ee7701532349`; seis workflows, onze jobs, 1516 Flutter, 1075 pgTAP (46 arquivos), 79 migrations byte-exatas; J04 status=met paid_colo_server=1 paid_colo_client=1. M79: 20261212020618, SHA-256 afb2d66e212e311d386f21b21bcec2ed25b08ea353e7690d98b491eef25dda94. R53 C1–C6 encerradas em CI descartável, não produção. O risco 57014 permanece: não reproduzido no HEAD homologado, causa raiz não demonstrada; diagnósticos e limite de 8s preservados.

## Subetapas
- A: auditoria do roadmap, contratos e baseline.
- B: J05 encadeado ao cadastro J04, mutações Pix/Espécie, parcial, ambíguo, reconciliação, excedente e estorno; oracle SQL independente e projeções reais de repositório, Dashboard e histórico.
- C: J05 falhas de resposta e confirmação sem retry cego, identidade de destinações e histórico preservado.
- D: J06 Storage privado, upload real, metadado, bytes/hash, helper leitura e negações por papéis; preservação após estorno.
- E: J06 falha induzida, reconciliação/limpeza de órfão com guarda de referência compartilhada/histórica, sem deleção insegura pelo cliente.
- F: gates acumulados, auditoria de 79 hashes e homologação integral no mesmo SHA.

A e implementação candidata B/D: `tool/ci/r5_financial_journey.dart` usa o mesmo evento de dois dias e a passagem J04. Oracle independente: 74070 esperados; 3000 Pix parcial de pagador distinto, 4000 Espécie ambíguo não quita destino, reconciliação para 7000 explícitos, 80000 excedente sem destinação, 87000 recebidos e 12930 acima do esperado, estorno lógico retorna 7000. SQL somente leitura, sessões reais, sem retry cego, negações sem mutação e bytes PNG sintéticos via repositório e Storage local. A fixture usa o pagamento excedente para provar persistência do comprovante após estorno. Os cinco novos marcadores são obrigatórios, não substituem os gates anteriores. O runtime mantém a regra conservadora: SupabaseReceiptsRepository não apaga objeto quando a confirmação de metadado é incerta; limpeza E e falha de resposta C ainda não demonstradas. Não declarar J06 ou R5.4 encerradas. Nenhuma alteração de lib/, migrations, credenciais, timeouts, volumes, RLS, ambiente hospedado, cobrança, R5.5/R6/F5. CI pendente.

## Baseline B/D and candidate C/E1

HEAD `32120e230f5d6868383c01697418fa572afcf1bd`: six workflows and eleven jobs approved (seven freshly audited), all five J05/J06 markers emitted, 1516 Flutter, 1075 pgTAP, 78 historical blobs plus M79 digest exact. C/E1 candidate adds real loopback HTTP response loss after successful upstream payment, reconciliation, receipt metadata and logical reversal; request counters forbid blind write retries. A separate pre-forward metadata fault creates an actual orphan after Storage upload and verifies its absence from the global metadata table. No client deletion, no migration changes. E2 privileged cleanup with concurrent reference fencing and shared/historical protection remains mandatory; do not mark R5.4 complete. Candidate CI pending.

## C/E1 corrective candidate

Realtime 325 on `69fe8ad` failed at payment_response_loss line 24: upstream success not observed. Existing J04 and five B/D markers passed. The fixture supplied an official payer UUID with an incompatible name (`R54 fault payer` vs `R5 student`); the installed record_payment contract rejects SNAPSHOT_PAYER_NAME_MISMATCH. The original sanitized log did not expose the SQL error. Candidate adds a real negative control with exact denial and unchanged ledger, uses the independently read official payer name, verifies it in active and historical projections, and reports only bounded upstream HTTP status and allowlisted error code. No security relaxation, migration change, retry, or timeout change. E2 remains blocked pending successful C/E1 CI.
