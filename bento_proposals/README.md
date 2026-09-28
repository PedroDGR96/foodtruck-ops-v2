# bento_proposals/ — propostas de melhoria da Bento

Quando a Bento repara numa melhoria possível, ela NÃO edita código: regista
aqui uma proposta (título, problema, mudança em diff ou spec, evidência).

Cada proposta vive na sua pasta:

  <slug>/proposal.json  — o que ela propôs (imutável)
  <slug>/status.json    — onde está no ciclo (a máquina muda)
  <slug>/gate.json      — saída real do portão (rspec/rubocop/brakeman/cobertura)
  <slug>/review.md      — revisão independente para o humano ler

O ciclo pára em `aguardando_humano`. Promover é um acto humano fora do ciclo
(aplicar à mão, correr `bin/ci`, deploy pelo processo normal).

Nada disto vive em `config/bento` (identidade/memória dela) — de propósito.
