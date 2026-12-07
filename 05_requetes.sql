-- =====================================================================
-- PharmaCam — Fichier 05_requetes.sql (MySQL 8)
-- Catalogue de 16 requêtes avancées sur le jeu de données 04_donnees.sql
-- (jointures multiples, GROUP BY / HAVING, sous-requêtes corrélées,
--  EXISTS / NOT EXISTS, CTE (WITH), fonctions de fenêtrage, agrégats
--  conditionnels).
-- Toutes les ventes comptées sont VALIDEE ; montants en FCFA.
-- Exécuter les requêtes une par une (Ctrl+Entrée dans Workbench) pour les
-- captures d'écran.
-- =====================================================================
USE pharmacam;


-- ---------------------------------------------------------------------
-- R01 — Lots qui périment dans moins de 90 jours et encore en stock
-- Objectif : prioriser les ventes (FEFO), les transferts ou les retours.
-- Techniques : jointure 4 tables, DATEDIFF, filtre sur intervalle de dates
-- ---------------------------------------------------------------------
SELECT ph.nom                                   AS pharmacie,
       p.nom_commercial                         AS produit,
       l.numero_lot,
       l.date_peremption,
       DATEDIFF(l.date_peremption, CURDATE())   AS jours_restants,
       s.quantite                               AS boites_en_stock,
       s.quantite * p.prix_public               AS valeur_prix_public
FROM stock_lot s
JOIN lot l        ON l.lot_id = s.lot_id
JOIN produit p    ON p.produit_id = l.produit_id
JOIN pharmacie ph ON ph.pharmacie_id = s.pharmacie_id
WHERE s.quantite > 0
  AND l.date_peremption >  CURDATE()
  AND l.date_peremption <= CURDATE() + INTERVAL 90 DAY
ORDER BY jours_restants, valeur_prix_public DESC;


-- ---------------------------------------------------------------------
-- R02 — Top 5 des produits les plus vendus sur les 12 derniers mois
-- Techniques : jointure 5 tables, GROUP BY, COUNT(DISTINCT), ORDER BY + LIMIT
-- ---------------------------------------------------------------------
SELECT p.nom_commercial                      AS produit,
       fg.libelle                            AS forme,
       p.dosage,
       SUM(lv.quantite)                      AS boites_vendues,
       COUNT(DISTINCT v.vente_id)            AS nb_ventes,
       SUM(lv.quantite * lv.prix_unitaire)   AS chiffre_affaires
FROM ligne_vente lv
JOIN vente v            ON v.vente_id = lv.vente_id AND v.statut = 'VALIDEE'
JOIN lot l              ON l.lot_id = lv.lot_id
JOIN produit p          ON p.produit_id = l.produit_id
JOIN forme_galenique fg ON fg.forme_id = p.forme_id
WHERE v.date_vente >= CURDATE() - INTERVAL 12 MONTH
GROUP BY p.produit_id, p.nom_commercial, fg.libelle, p.dosage
ORDER BY boites_vendues DESC
LIMIT 5;


-- ---------------------------------------------------------------------
-- R03 — Chiffre d'affaires par pharmacie, panier moyen et part du réseau
-- Techniques : GROUP BY, agrégat dans une fonction de fenêtrage SUM(...) OVER ()
-- ---------------------------------------------------------------------
SELECT ph.code,
       ph.nom                                                   AS pharmacie,
       COUNT(DISTINCT v.vente_id)                               AS nb_ventes,
       SUM(lv.quantite * lv.prix_unitaire)                      AS chiffre_affaires,
       ROUND(SUM(lv.quantite * lv.prix_unitaire)
             / COUNT(DISTINCT v.vente_id))                      AS panier_moyen,
       ROUND(100 * SUM(lv.quantite * lv.prix_unitaire)
             / SUM(SUM(lv.quantite * lv.prix_unitaire)) OVER (), 2) AS part_reseau_pct
FROM pharmacie ph
JOIN vente v        ON v.pharmacie_id = ph.pharmacie_id AND v.statut = 'VALIDEE'
JOIN ligne_vente lv ON lv.vente_id = v.vente_id
GROUP BY ph.pharmacie_id, ph.code, ph.nom
ORDER BY chiffre_affaires DESC;


-- ---------------------------------------------------------------------
-- R04 — Alertes de rupture et de stock sous le seuil minimal
-- Calcule la quantité à commander (jusqu'au seuil maximal) et signale
-- si une commande est déjà en cours pour ce produit.
-- Techniques : CTE, LEFT JOIN, COALESCE, CASE, sous-requête corrélée EXISTS
-- ---------------------------------------------------------------------
WITH stock_dispo AS (
    SELECT s.pharmacie_id, l.produit_id, SUM(s.quantite) AS quantite
    FROM stock_lot s
    JOIN lot l ON l.lot_id = s.lot_id
    WHERE l.date_peremption > CURDATE()          -- les lots périmés ne comptent pas
    GROUP BY s.pharmacie_id, l.produit_id
)
SELECT ph.nom                                         AS pharmacie,
       p.nom_commercial                               AS produit,
       ss.seuil_min,
       ss.seuil_max,
       COALESCE(sd.quantite, 0)                       AS stock_disponible,
       CASE WHEN COALESCE(sd.quantite, 0) = 0 THEN 'RUPTURE'
            ELSE 'SOUS LE SEUIL' END                  AS niveau_alerte,
       ss.seuil_max - COALESCE(sd.quantite, 0)        AS quantite_a_commander,
       IF(EXISTS (SELECT 1
                  FROM commande c
                  JOIN ligne_commande lc ON lc.commande_id = c.commande_id
                  WHERE c.pharmacie_id = ss.pharmacie_id
                    AND lc.produit_id  = ss.produit_id
                    AND c.statut IN ('BROUILLON', 'ENVOYEE')),
          'Oui', 'Non')                               AS commande_en_cours
FROM seuil_stock ss
JOIN pharmacie ph          ON ph.pharmacie_id = ss.pharmacie_id
JOIN produit p             ON p.produit_id = ss.produit_id
LEFT JOIN stock_dispo sd   ON sd.pharmacie_id = ss.pharmacie_id
                          AND sd.produit_id   = ss.produit_id
WHERE COALESCE(sd.quantite, 0) < ss.seuil_min
ORDER BY niveau_alerte, pharmacie, produit;


-- ---------------------------------------------------------------------
-- R05 — Lots périmés encore en stock : boîtes à détruire et perte à l'achat
-- (seulement les officines dont la perte dépasse 10 000 FCFA)
-- Techniques : CTE (prix d'achat moyen par lot), GROUP BY + HAVING
-- ---------------------------------------------------------------------
WITH prix_achat AS (
    SELECT lot_id, AVG(prix_achat_unitaire) AS prix_achat
    FROM ligne_reception
    GROUP BY lot_id
)
SELECT ph.nom                                   AS pharmacie,
       COUNT(*)                                 AS nb_lots_perimes,
       SUM(s.quantite)                          AS boites_a_detruire,
       ROUND(SUM(s.quantite * pa.prix_achat))   AS perte_fcfa,
       MIN(l.date_peremption)                   AS plus_ancienne_peremption
FROM stock_lot s
JOIN lot l         ON l.lot_id = s.lot_id
JOIN pharmacie ph  ON ph.pharmacie_id = s.pharmacie_id
JOIN prix_achat pa ON pa.lot_id = s.lot_id
WHERE s.quantite > 0
  AND l.date_peremption <= CURDATE()
GROUP BY ph.pharmacie_id, ph.nom
HAVING SUM(s.quantite * pa.prix_achat) >= 10000
ORDER BY perte_fcfa DESC;


-- ---------------------------------------------------------------------
-- R06 — Évolution mensuelle du chiffre d'affaires du réseau
-- Techniques : CTE, DATE_FORMAT, fonctions de fenêtrage LAG() et SUM() cumulée
-- ---------------------------------------------------------------------
WITH ca_mensuel AS (
    SELECT DATE_FORMAT(v.date_vente, '%Y-%m')  AS mois,
           COUNT(DISTINCT v.vente_id)          AS nb_ventes,
           SUM(lv.quantite * lv.prix_unitaire) AS chiffre_affaires
    FROM vente v
    JOIN ligne_vente lv ON lv.vente_id = v.vente_id
    WHERE v.statut = 'VALIDEE'
    GROUP BY DATE_FORMAT(v.date_vente, '%Y-%m')
)
SELECT mois,
       nb_ventes,
       chiffre_affaires,
       LAG(chiffre_affaires) OVER (ORDER BY mois)                     AS ca_mois_precedent,
       ROUND(100 * (chiffre_affaires - LAG(chiffre_affaires) OVER (ORDER BY mois))
                 / LAG(chiffre_affaires) OVER (ORDER BY mois), 1)     AS evolution_pct,
       SUM(chiffre_affaires) OVER (ORDER BY mois)                     AS ca_cumule
FROM ca_mensuel
ORDER BY mois;


-- ---------------------------------------------------------------------
-- R07 — Les 3 meilleurs produits (en CA) de chacune des 6 officines historiques
-- Techniques : CTE en cascade, RANK() OVER (PARTITION BY ...)
-- ---------------------------------------------------------------------
WITH ventes_produit AS (
    SELECT v.pharmacie_id, l.produit_id,
           SUM(lv.quantite)                    AS boites,
           SUM(lv.quantite * lv.prix_unitaire) AS chiffre_affaires
    FROM ligne_vente lv
    JOIN vente v ON v.vente_id = lv.vente_id AND v.statut = 'VALIDEE'
    JOIN lot l   ON l.lot_id = lv.lot_id
    GROUP BY v.pharmacie_id, l.produit_id
),
classement AS (
    SELECT vp.*,
           RANK() OVER (PARTITION BY vp.pharmacie_id ORDER BY vp.chiffre_affaires DESC) AS rang
    FROM ventes_produit vp
)
SELECT ph.nom AS pharmacie, c.rang, p.nom_commercial AS produit, c.boites, c.chiffre_affaires
FROM classement c
JOIN pharmacie ph ON ph.pharmacie_id = c.pharmacie_id
JOIN produit p    ON p.produit_id = c.produit_id
WHERE c.rang <= 3
  AND ph.code LIKE 'PH-%'                         -- officines historiques (PH-AK, PH-BO...)
ORDER BY ph.nom, c.rang;


-- ---------------------------------------------------------------------
-- R08 — Fiabilité des fournisseurs : délai réel vs délai annoncé,
-- livraisons partielles ou en plusieurs bons (fournisseurs ≥ 5 commandes livrées)
-- Techniques : table dérivée, DATEDIFF, agrégats conditionnels, HAVING
-- ---------------------------------------------------------------------
SELECT f.raison_sociale                                         AS fournisseur,
       f.ville,
       f.delai_livraison_jours                                  AS delai_annonce_j,
       COUNT(*)                                                 AS commandes_livrees,
       ROUND(AVG(DATEDIFF(cr.premiere_reception, cr.date_commande)), 1) AS delai_reel_moyen_j,
       SUM(cr.statut = 'PARTIELLE')                             AS livraisons_partielles,
       SUM(cr.nb_bons > 1)                                      AS livrees_en_plusieurs_fois,
       ROUND(100 * AVG(cr.statut = 'PARTIELLE'), 1)             AS taux_partiel_pct
FROM (
    SELECT c.commande_id, c.fournisseur_id, c.date_commande, c.statut,
           MIN(r.date_reception) AS premiere_reception,
           COUNT(*)              AS nb_bons
    FROM commande c
    JOIN reception r ON r.commande_id = c.commande_id
    GROUP BY c.commande_id, c.fournisseur_id, c.date_commande, c.statut
) cr
JOIN fournisseur f ON f.fournisseur_id = cr.fournisseur_id
GROUP BY f.fournisseur_id, f.raison_sociale, f.ville, f.delai_livraison_jours
HAVING COUNT(*) >= 5
ORDER BY commandes_livrees DESC;


-- ---------------------------------------------------------------------
-- R09 — Rappels de lots OUVERTS : patients identifiés à contacter
-- (traçabilité descendante lot -> vente -> patient)
-- Techniques : jointure 6 tables, filtre sur statut
-- ---------------------------------------------------------------------
SELECT r.rappel_id,
       DATE(r.date_alerte)                           AS date_alerte,
       r.motif,
       p.nom_commercial                              AS produit,
       l.numero_lot,
       ph.nom                                        AS vendu_par,
       DATE(v.date_vente)                            AS date_vente,
       CONCAT(pa.nom, ' ', COALESCE(pa.prenom, ''))  AS patient,
       pa.telephone,
       lv.quantite                                   AS boites
FROM rappel_lot r
JOIN lot l          ON l.lot_id = r.lot_id
JOIN produit p      ON p.produit_id = l.produit_id
JOIN ligne_vente lv ON lv.lot_id = r.lot_id
JOIN vente v        ON v.vente_id = lv.vente_id AND v.statut = 'VALIDEE'
JOIN patient pa     ON pa.patient_id = v.patient_id
JOIN pharmacie ph   ON ph.pharmacie_id = v.pharmacie_id
WHERE r.statut = 'OUVERT'
ORDER BY r.date_alerte DESC, l.numero_lot, date_vente;


-- ---------------------------------------------------------------------
-- R10 — Patients fidèles (au moins 8 achats) : montant, ordonnances, dernière visite
-- Techniques : GROUP BY + HAVING, COUNT(DISTINCT), TIMESTAMPDIFF
-- ---------------------------------------------------------------------
SELECT pa.patient_id,
       CONCAT(pa.nom, ' ', COALESCE(pa.prenom, ''))      AS patient,
       pa.quartier,
       TIMESTAMPDIFF(YEAR, pa.date_naissance, CURDATE()) AS age,
       COUNT(DISTINCT v.vente_id)                        AS nb_achats,
       COUNT(DISTINCT v.ordonnance_id)                   AS nb_ordonnances,
       SUM(lv.quantite * lv.prix_unitaire)               AS montant_total,
       DATE(MAX(v.date_vente))                           AS derniere_visite
FROM patient pa
JOIN vente v        ON v.patient_id = pa.patient_id AND v.statut = 'VALIDEE'
JOIN ligne_vente lv ON lv.vente_id = v.vente_id
GROUP BY pa.patient_id, pa.nom, pa.prenom, pa.quartier, pa.date_naissance
HAVING COUNT(DISTINCT v.vente_id) >= 8
ORDER BY montant_total DESC
LIMIT 20;


-- ---------------------------------------------------------------------
-- R11 — Top 10 des prescripteurs (au moins 10 ordonnances délivrées)
-- Techniques : jointure 4 tables, GROUP BY + HAVING, COUNT(DISTINCT)
-- ---------------------------------------------------------------------
SELECT pr.numero_ordre,
       CONCAT('Dr ', pr.nom, ' ', COALESCE(pr.prenom, '')) AS prescripteur,
       pr.specialite,
       COUNT(DISTINCT o.ordonnance_id)                     AS nb_ordonnances,
       COUNT(DISTINCT o.patient_id)                        AS nb_patients,
       SUM(lv.quantite * lv.prix_unitaire)                 AS montant_delivre
FROM prescripteur pr
JOIN ordonnance o   ON o.prescripteur_id = pr.prescripteur_id
JOIN vente v        ON v.ordonnance_id = o.ordonnance_id AND v.statut = 'VALIDEE'
JOIN ligne_vente lv ON lv.vente_id = v.vente_id
GROUP BY pr.prescripteur_id, pr.numero_ordre, pr.nom, pr.prenom, pr.specialite
HAVING COUNT(DISTINCT o.ordonnance_id) >= 10
ORDER BY montant_delivre DESC
LIMIT 10;


-- ---------------------------------------------------------------------
-- R12 — Modes de paiement par officine (tableau croisé), officines ≥ 50 ventes
-- Techniques : table dérivée (montant par vente), agrégats conditionnels
--              SUM(condition) et SUM(CASE ...), HAVING
-- ---------------------------------------------------------------------
SELECT ph.nom                                                AS pharmacie,
       COUNT(*)                                              AS nb_ventes,
       SUM(v.mode_paiement = 'ESPECES')                      AS especes,
       SUM(v.mode_paiement = 'MOBILE_MONEY')                 AS mobile_money,
       SUM(v.mode_paiement = 'CARTE')                        AS carte,
       SUM(v.mode_paiement = 'ASSURANCE')                    AS assurance,
       SUM(t.montant)                                        AS chiffre_affaires,
       ROUND(100 * SUM(CASE WHEN v.mode_paiement = 'MOBILE_MONEY' THEN t.montant ELSE 0 END)
                 / SUM(t.montant), 1)                        AS part_ca_mobile_money_pct
FROM vente v
JOIN pharmacie ph ON ph.pharmacie_id = v.pharmacie_id
JOIN (SELECT vente_id, SUM(quantite * prix_unitaire) AS montant
      FROM ligne_vente
      GROUP BY vente_id) t ON t.vente_id = v.vente_id
WHERE v.statut = 'VALIDEE'
GROUP BY ph.pharmacie_id, ph.nom
HAVING COUNT(*) >= 50
ORDER BY nb_ventes DESC;


-- ---------------------------------------------------------------------
-- R13 — Employés dont le CA dépasse la moyenne des employés de leur officine
-- Techniques : HAVING avec sous-requête corrélée (moyenne par officine)
-- ---------------------------------------------------------------------
SELECT ph.nom                                    AS pharmacie,
       CONCAT(e.prenom, ' ', e.nom)              AS employe,
       e.fonction,
       COUNT(DISTINCT v.vente_id)                AS nb_ventes,
       SUM(lv.quantite * lv.prix_unitaire)       AS chiffre_affaires
FROM employe e
JOIN pharmacie ph   ON ph.pharmacie_id = e.pharmacie_id
JOIN vente v        ON v.employe_id = e.employe_id AND v.statut = 'VALIDEE'
JOIN ligne_vente lv ON lv.vente_id = v.vente_id
WHERE ph.code LIKE 'PH-%'
GROUP BY e.employe_id, e.pharmacie_id, ph.nom, e.prenom, e.nom, e.fonction
HAVING SUM(lv.quantite * lv.prix_unitaire) > (
         SELECT AVG(ca_employe)
         FROM (SELECT v2.employe_id, v2.pharmacie_id,
                      SUM(lv2.quantite * lv2.prix_unitaire) AS ca_employe
               FROM vente v2
               JOIN ligne_vente lv2 ON lv2.vente_id = v2.vente_id
               WHERE v2.statut = 'VALIDEE'
               GROUP BY v2.employe_id, v2.pharmacie_id) ca
         WHERE ca.pharmacie_id = e.pharmacie_id)
ORDER BY pharmacie, chiffre_affaires DESC;


-- ---------------------------------------------------------------------
-- R14 — Flux de transferts entre officines (au moins 5 boîtes transférées)
-- Techniques : double jointure sur la même table (alias), agrégats
--              conditionnels, TIMESTAMPDIFF, HAVING
-- ---------------------------------------------------------------------
SELECT src.nom                                   AS officine_source,
       dst.nom                                   AS officine_destination,
       COUNT(*)                                  AS nb_transferts,
       SUM(t.quantite)                           AS boites,
       SUM(t.statut = 'RECU')                    AS recus,
       SUM(t.statut = 'EN_TRANSIT')              AS en_transit,
       SUM(t.statut = 'ANNULE')                  AS annules,
       ROUND(AVG(TIMESTAMPDIFF(HOUR, t.date_envoi, t.date_reception)), 1) AS duree_moyenne_h
FROM transfert t
JOIN pharmacie src ON src.pharmacie_id = t.pharmacie_source
JOIN pharmacie dst ON dst.pharmacie_id = t.pharmacie_dest
GROUP BY src.pharmacie_id, src.nom, dst.pharmacie_id, dst.nom
HAVING SUM(t.quantite) >= 5
ORDER BY boites DESC;


-- ---------------------------------------------------------------------
-- R15 — Stock dormant : produits en stock (non périmés) sans aucune vente
-- depuis 90 jours dans l'officine, valeur ≥ 20 000 FCFA
-- Techniques : NOT EXISTS corrélé, GROUP BY + HAVING
-- ---------------------------------------------------------------------
SELECT ph.nom                           AS pharmacie,
       p.nom_commercial                 AS produit,
       SUM(s.quantite)                  AS boites_en_stock,
       SUM(s.quantite * p.prix_public)  AS valeur_prix_public,
       MIN(l.date_peremption)           AS prochaine_peremption
FROM stock_lot s
JOIN lot l        ON l.lot_id = s.lot_id
JOIN produit p    ON p.produit_id = l.produit_id
JOIN pharmacie ph ON ph.pharmacie_id = s.pharmacie_id
WHERE s.quantite > 0
  AND l.date_peremption > CURDATE()
  AND NOT EXISTS (
        SELECT 1
        FROM ligne_vente lv
        JOIN vente v ON v.vente_id = lv.vente_id
        JOIN lot l2  ON l2.lot_id = lv.lot_id
        WHERE v.pharmacie_id = s.pharmacie_id
          AND l2.produit_id  = l.produit_id
          AND v.statut = 'VALIDEE'
          AND v.date_vente >= CURDATE() - INTERVAL 90 DAY)
GROUP BY ph.pharmacie_id, ph.nom, p.produit_id, p.nom_commercial
HAVING SUM(s.quantite * p.prix_public) >= 20000
ORDER BY valeur_prix_public DESC
LIMIT 25;


-- ---------------------------------------------------------------------
-- R16 (bonus) — Marge brute par produit : 10 produits les plus rentables
-- Techniques : deux CTE agrégées puis jointure, calcul de taux
-- ---------------------------------------------------------------------
WITH achats AS (
    SELECT l.produit_id,
           SUM(lr.quantite * lr.prix_achat_unitaire) / SUM(lr.quantite) AS prix_achat_moyen
    FROM ligne_reception lr
    JOIN lot l ON l.lot_id = lr.lot_id
    GROUP BY l.produit_id
),
ventes AS (
    SELECT l.produit_id,
           SUM(lv.quantite)                    AS boites,
           SUM(lv.quantite * lv.prix_unitaire) AS chiffre_affaires
    FROM ligne_vente lv
    JOIN vente v ON v.vente_id = lv.vente_id AND v.statut = 'VALIDEE'
    JOIN lot l   ON l.lot_id = lv.lot_id
    GROUP BY l.produit_id
)
SELECT d.libelle                                                    AS dci,
       p.nom_commercial                                             AS produit,
       ve.boites,
       ve.chiffre_affaires,
       ROUND(ve.boites * a.prix_achat_moyen)                        AS cout_achat,
       ROUND(ve.chiffre_affaires - ve.boites * a.prix_achat_moyen)  AS marge_brute,
       ROUND(100 * (ve.chiffre_affaires - ve.boites * a.prix_achat_moyen)
                 / ve.chiffre_affaires, 1)                          AS taux_marge_pct
FROM ventes ve
JOIN achats a  ON a.produit_id = ve.produit_id
JOIN produit p ON p.produit_id = ve.produit_id
JOIN dci d     ON d.dci_id = p.dci_id
ORDER BY marge_brute DESC
LIMIT 10;
