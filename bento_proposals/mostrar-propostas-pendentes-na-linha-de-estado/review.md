---
title: "Revisão: Mostrar propostas pendentes na linha de estado"
kind: review
comments: none
---

# Revisão: Mostrar propostas pendentes na linha de estado

## Âmbito e veredito

**Veredito: proposta verde — pronta para o humano decidir.**

Proposta de bento em 2026-09-28T00:13:48Z, estado do ciclo: aguardar revisão humana.
A autoria (proposal.json) e o veredito do portão (gate.json) foram lidos, não tocados — esta revisão é um passo separado.

## A proposta

Problema observado: as propostas registadas são invisíveis no dia-a-dia: nada na linha de estado diz que há propostas por rever

Evidência: bento_proposals/ existe mas nenhum painel a mostra; console de 27/09 sem menção

Mudança (spec):

```
Incluir em BentoStatus#summary e #line a contagem de propostas em app/services/bento_status.rb por ler bento_proposals/ via BentoProposal.list. Só leitura; sem migração; sem tocar em config/bento; com spec.
```

## Portão (saída real, 2026-09-28T00:18:48Z)

| verificação | comando | saída | resultado |
| --- | --- | --- | --- |
| rubocop | `bundle exec rubocop` | 0 | ok |
| brakeman | `bundle exec brakeman --no-pager` | 0 | ok |
| rspec | `bundle exec rspec` | 0 | ok |

Cobertura de linha: 99.31% (mínimo 95.0).

## Verificação

- RuboCop, Brakeman e RSpec correram mesmo; as saídas integrais estão em gate.json (cortadas a 6000 caracteres por verificação).
- Nenhum passo deste ciclo promove, funde ou implanta nada — ver etapa 5.

## Próximos passos humanos (fora do ciclo)

- Ler o diff acima e o gate.json na íntegra.
- Se aprovar: aplicar à mão (`git apply` do diff revisto), correr `bin/ci` e fazer deploy pelo processo normal.
- Se recusar: apagar a pasta da proposta ou deixá-la como registo.
