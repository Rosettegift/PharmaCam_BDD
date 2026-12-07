-- =====================================================================
-- PharmaCam — Fichier 03_tests_regles.sql (MySQL 8)
-- Jeu d'essai minimal prouvant que les règles de gestion sont appliquées.
-- (Le jeu de données volumineux, ≥ 100 lignes par table, est produit à part.)
-- À exécuter sur une base vide, juste après 01_schema.sql et 02_regles_gestion.sql.
--
-- Les tests « doivent être refusés » passent par la procédure sp_test_refus,
-- qui exécute l'instruction, capture l'erreur et affiche :
--   OK : refusée          -> la règle a bien bloqué l'opération
--   ECHEC : acceptée      -> la règle n'a PAS fonctionné
-- =====================================================================
USE pharmacam;

DROP PROCEDURE IF EXISTS sp_test_refus;
DELIMITER $$
CREATE PROCEDURE sp_test_refus(IN p_test VARCHAR(10), IN p_sql TEXT)
BEGIN
    DECLARE v_msg TEXT DEFAULT NULL;
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;

    SET @sql_test = p_sql;
    PREPARE st FROM @sql_test;
    EXECUTE st;
    DEALLOCATE PREPARE st;

    SELECT p_test AS test,
           IF(v_msg IS NULL, 'ECHEC : acceptée', 'OK : refusée') AS resultat,
           v_msg AS message_du_sgbd;
END$$
DELIMITER ;

-- ---------------------------------------------------------------------
-- Données de départ
-- ---------------------------------------------------------------------
INSERT INTO dci (libelle) VALUES ('Paracétamol'), ('Amoxicilline');
INSERT INTO forme_galenique (libelle) VALUES ('Comprimé'), ('Gélule');
INSERT INTO pharmacie (code, nom, quartier) VALUES
  ('PH-AK', 'Pharmacie PharmaCam Akwa', 'Akwa'),
  ('PH-BO', 'Pharmacie PharmaCam Bonapriso', 'Bonapriso');
INSERT INTO employe (pharmacie_id, matricule, nom, fonction) VALUES
  (1, 'E001', 'Ngo Bassa', 'PHARMACIEN'), (2, 'E002', 'Ekwalla', 'PHARMACIEN');
INSERT INTO fournisseur (raison_sociale) VALUES ('Grossiste Fictif Littoral');
INSERT INTO produit (code_cip, nom_commercial, dci_id, forme_id, dosage, conditionnement, prix_public, sur_ordonnance) VALUES
  ('3400000000011', 'Doliprane', 1, 1, '500 mg', 'Boîte de 16', 1200, FALSE),
  ('3400000000028', 'Amoxil',    2, 2, '500 mg', 'Boîte de 12', 2500, TRUE);
INSERT INTO prescripteur (numero_ordre, nom) VALUES ('ONMC-0001', 'Dr Fictif');
INSERT INTO patient (nom, prenom, telephone) VALUES ('Patient', 'Test', '600000000');
INSERT INTO ordonnance (patient_id, prescripteur_id, date_prescription) VALUES (1, 1, CURDATE());

-- Lots : DOL-A périme bientôt, DOL-B plus tard, DOL-X déjà périmé ; AMX-1 = Amoxil
INSERT INTO lot (produit_id, numero_lot, date_fabrication, date_peremption) VALUES
  (1, 'DOL-A', CURDATE() - INTERVAL 700 DAY, CURDATE() + INTERVAL 60 DAY),
  (1, 'DOL-B', CURDATE() - INTERVAL 300 DAY, CURDATE() + INTERVAL 400 DAY),
  (1, 'DOL-X', CURDATE() - INTERVAL 900 DAY, CURDATE() - INTERVAL 5 DAY),
  (2, 'AMX-1', CURDATE() - INTERVAL 100 DAY, CURDATE() + INTERVAL 500 DAY);

INSERT INTO commande (pharmacie_id, fournisseur_id, employe_id) VALUES (1, 1, 1);
INSERT INTO ligne_commande VALUES (1, 1, 100, 800), (1, 2, 20, 1800);
INSERT INTO reception (commande_id, employe_id, numero_bl) VALUES (1, 1, 'BL-001');
INSERT INTO ligne_reception VALUES (1, 1, 10, 800), (1, 2, 50, 800), (1, 4, 20, 1800);

SELECT '--- T1 stock après réception (attendu : AMX-1 20, DOL-A 10, DOL-B 50)' AS test;
SELECT l.numero_lot, s.quantite FROM stock_lot s JOIN lot l USING (lot_id) ORDER BY 1;

-- T2 : réception d'un lot périmé
CALL sp_test_refus('T2', 'INSERT INTO ligne_reception VALUES (1, 3, 5, 800)');

-- Vente anonyme n°1
INSERT INTO vente (pharmacie_id, employe_id) VALUES (1, 1);
SET @v1 = LAST_INSERT_ID();

-- T3 : vente de DOL-B alors que DOL-A périme avant (FEFO)
CALL sp_test_refus('T3', CONCAT('INSERT INTO ligne_vente VALUES (', @v1, ', 2, 1, 1200)'));

-- T4 : vente d'Amoxil sans ordonnance
CALL sp_test_refus('T4', CONCAT('INSERT INTO ligne_vente VALUES (', @v1, ', 4, 1, 2500)'));

SELECT '--- T5 procédure FEFO : 14 boîtes -> 10 sur DOL-A puis 4 sur DOL-B' AS test;
START TRANSACTION;
CALL sp_vendre_produit(@v1, 1, 14);
COMMIT;
SELECT l.numero_lot, lv.quantite FROM ligne_vente lv JOIN lot l USING (lot_id) WHERE vente_id = @v1;
SELECT l.numero_lot, s.quantite FROM stock_lot s JOIN lot l USING (lot_id) ORDER BY 1;

-- Nouvelle livraison : lot DOL-C qui périme dans 30 jours (pour l'alerte T12)
INSERT INTO lot (produit_id, numero_lot, date_fabrication, date_peremption)
VALUES (1, 'DOL-C', CURDATE() - INTERVAL 700 DAY, CURDATE() + INTERVAL 30 DAY);
SET @lot_c = LAST_INSERT_ID();
INSERT INTO reception (commande_id, employe_id, numero_bl) VALUES (1, 1, 'BL-002');
INSERT INTO ligne_reception VALUES (LAST_INSERT_ID(), @lot_c, 5, 800);
-- Seuil minimal d'Amoxil à Bonapriso (pour l'alerte T12)
INSERT INTO seuil_stock VALUES (2, 2, 10, 40);

-- T6 : ordonnance du patient 1 utilisée pour une vente au patient 2
INSERT INTO patient (nom) VALUES ('Autre');
CALL sp_test_refus('T6', 'INSERT INTO vente (pharmacie_id, employe_id, patient_id, ordonnance_id) VALUES (1, 1, 2, 1)');

SELECT '--- T7 vente d''Amoxil avec ordonnance valide (attendu : 2 boîtes sur AMX-1)' AS test;
START TRANSACTION;
INSERT INTO vente (pharmacie_id, employe_id, patient_id, ordonnance_id) VALUES (1, 1, 1, 1);
SET @v2 = LAST_INSERT_ID();
CALL sp_vendre_produit(@v2, 2, 2);
COMMIT;
SELECT l.numero_lot, lv.quantite FROM ligne_vente lv JOIN lot l USING (lot_id) WHERE vente_id = @v2;

-- T8 : quantité supérieure au stock
INSERT INTO vente (pharmacie_id, employe_id) VALUES (1, 1);
SET @v3 = LAST_INSERT_ID();
CALL sp_test_refus('T8', CONCAT('CALL sp_vendre_produit(', @v3, ', 1, 1000)'));

SELECT '--- T9 transfert de 6 AMX-1 Akwa -> Bonapriso puis réception (attendu : 12 / 6)' AS test;
INSERT INTO transfert (lot_id, pharmacie_source, pharmacie_dest, quantite, employe_id) VALUES (4, 1, 2, 6, 1);
UPDATE transfert SET statut = 'RECU', date_reception = NOW() WHERE transfert_id = LAST_INSERT_ID();
SELECT s.pharmacie_id, l.numero_lot, s.quantite FROM stock_lot s JOIN lot l USING (lot_id)
WHERE l.numero_lot = 'AMX-1' ORDER BY 1;

-- T10 : transfert supérieur au stock
CALL sp_test_refus('T10', 'INSERT INTO transfert (lot_id, pharmacie_source, pharmacie_dest, quantite, employe_id) VALUES (4, 1, 2, 500, 1)');

SELECT '--- T11 rappel du lot AMX-1 (attendu : 2 stocks + 1 vente avec téléphone)' AS test;
CALL sp_rappel_lot(4, 'Autorité de santé (fictif)', 'Défaut de qualité', 1);

SELECT '--- T12 alertes (attendu : DOL-C à 30 jours, Amoxil sous le seuil à Bonapriso)' AS test;
SELECT type_alerte, pharmacie, produit, numero_lot, quantite, jours_restants FROM v_alertes;

SELECT '--- T13 traçabilité complète du lot AMX-1' AS test;
SELECT DATE(date_mvt) AS jour, type_mvt, pharmacie_id, quantite, tiers
FROM v_mouvements_lot WHERE lot_id = 4 ORDER BY date_mvt, type_mvt;

SELECT '--- T14 réconciliation : stock stocké = somme des mouvements (attendu : 0 ligne)' AS test;
SELECT s.pharmacie_id, s.lot_id, s.quantite AS stock_stocke,
       COALESCE(SUM(m.quantite), 0) AS stock_recalcule
FROM stock_lot s
LEFT JOIN v_mouvements_lot m ON m.lot_id = s.lot_id AND m.pharmacie_id = s.pharmacie_id
GROUP BY s.pharmacie_id, s.lot_id, s.quantite
HAVING s.quantite <> COALESCE(SUM(m.quantite), 0);
