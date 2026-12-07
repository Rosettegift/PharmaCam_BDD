# PharmaCam — Base de données (Projet 3) — version MySQL

Traçabilité des lots de médicaments et gestion des péremptions pour un réseau de six officines (données fictives).
SGBD : **MySQL 8.0.16 ou plus récent** (les contraintes CHECK ne sont appliquées qu'à partir de 8.0.16).
Vérifier la version : `SELECT VERSION();`

## Ordre d'exécution

### En ligne de commande

```bash
mysql -u root -p < 01_schema.sql                 # crée la base pharmacam, les tables, contraintes, index
mysql -u root -p pharmacam < 02_regles_gestion.sql  # déclencheurs, procédures, vues
mysql -u root -p pharmacam < 03_tests_regles.sql    # 14 tests des règles de gestion
```

### Dans MySQL Workbench

Pour chaque fichier, dans l'ordre 01, 02, 03 : *File > Open SQL Script*, puis l'éclair (Execute) pour tout exécuter.
Les fichiers contiennent des instructions `DELIMITER`, que Workbench et le client `mysql` comprennent.

`01_schema.sql` supprime et recrée la base `pharmacam` : il peut être rejoué à tout moment.
`03_tests_regles.sql` s'exécute sur une base vide (juste après 01 et 02).

## Lire les résultats des tests

- Les tests de refus (T2, T3, T4, T6, T8, T10) affichent une ligne `OK : refusée` avec le message d'erreur.
  Si une ligne affiche `ECHEC : acceptée`, la règle correspondante ne fonctionne pas.
- Les autres tests affichent un titre avec le résultat attendu, puis le résultat obtenu.

## Contenu

| Fichier | Rôle |
| --- | --- |
| 01_schema.sql | 20 tables (15 métier, 4 référence/paramétrage, 1 suivi), PK/FK/UNIQUE/CHECK/DEFAULT, index |
| 02_regles_gestion.sql | 6 déclencheurs (réception, vente, transfert), `sp_vendre_produit` (FEFO), `sp_rappel_lot`, vues `v_stock_produit`, `v_alertes`, `v_mouvements_lot` |
| 03_tests_regles.sql | Scénarios prouvant chaque règle |
| pharmacam_modele.dbml | Modèle à coller sur dbdiagram.io pour obtenir le schéma graphique |

## Exemples d'utilisation

```sql
USE pharmacam;

-- Vendre 3 boîtes du produit 1 dans la vente 10 : la base choisit les lots (FEFO)
START TRANSACTION;
CALL sp_vendre_produit(10, 1, 3);
COMMIT;

-- Rappel du lot 4 : où est-il, à qui a-t-il été vendu ?
CALL sp_rappel_lot(4, 'Autorité de santé', 'Défaut de qualité', 1);

-- Alertes de péremption (< 90 jours) et de rupture
SELECT * FROM v_alertes;
```

`sp_vendre_produit` peut insérer plusieurs lignes de vente : appelez-la dans une transaction,
avec l'insertion de l'en-tête de vente, pour que tout soit validé ou annulé ensemble.
