-- =====================================================================
-- PharmaCam — Fichier 02_regles_gestion.sql (MySQL 8)
-- Règles de gestion traduites en déclencheurs, procédures et vues
-- À exécuter après 01_schema.sql : mysql -u root -p pharmacam < 02_regles_gestion.sql
-- Les erreurs métier sont levées avec SIGNAL SQLSTATE '45000'.
-- =====================================================================
USE pharmacam;

DELIMITER $$

-- ---------------------------------------------------------------------
-- RG10/RG11 — Réception : lot non périmé, produit présent dans la commande
-- ---------------------------------------------------------------------
CREATE TRIGGER trg_ligne_reception_bi
BEFORE INSERT ON ligne_reception
FOR EACH ROW
BEGIN
    DECLARE v_date_rec DATETIME;
    DECLARE v_commande INT;
    DECLARE v_peremp   DATE;
    DECLARE v_produit  INT;
    DECLARE v_msg      VARCHAR(255);

    SELECT r.date_reception, r.commande_id INTO v_date_rec, v_commande
    FROM reception r WHERE r.reception_id = NEW.reception_id;

    SELECT l.date_peremption, l.produit_id INTO v_peremp, v_produit
    FROM lot l WHERE l.lot_id = NEW.lot_id;

    IF v_peremp <= DATE(v_date_rec) THEN
        SET v_msg = CONCAT('RG10 : le lot ', NEW.lot_id, ' est périmé (', v_peremp, '), réception refusée');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM ligne_commande lc
                   WHERE lc.commande_id = v_commande AND lc.produit_id = v_produit) THEN
        SET v_msg = CONCAT('RG11 : le produit ', v_produit, ' ne figure pas dans la commande ', v_commande);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
END$$

-- RG12 — Toute réception augmente le stock de l'officine qui a commandé
CREATE TRIGGER trg_ligne_reception_ai
AFTER INSERT ON ligne_reception
FOR EACH ROW
BEGIN
    DECLARE v_pharmacie SMALLINT;

    SELECT c.pharmacie_id INTO v_pharmacie
    FROM reception r JOIN commande c ON c.commande_id = r.commande_id
    WHERE r.reception_id = NEW.reception_id;

    INSERT INTO stock_lot (pharmacie_id, lot_id, quantite)
    VALUES (v_pharmacie, NEW.lot_id, NEW.quantite)
    ON DUPLICATE KEY UPDATE quantite = quantite + NEW.quantite;
END$$

-- ---------------------------------------------------------------------
-- RG13/RG14/RG15/RG16 — Vente d'un lot :
--   lot non périmé, ordonnance si produit listé, stock suffisant, FEFO
-- ---------------------------------------------------------------------
CREATE TRIGGER trg_ligne_vente_bi
BEFORE INSERT ON ligne_vente
FOR EACH ROW
BEGIN
    DECLARE v_pharmacie  SMALLINT;
    DECLARE v_date_vente DATETIME;
    DECLARE v_ordonnance INT;
    DECLARE v_produit    INT;
    DECLARE v_numero     VARCHAR(30);
    DECLARE v_peremp     DATE;
    DECLARE v_sur_ord    BOOLEAN;
    DECLARE v_stock      INT;
    DECLARE v_plus_ancien VARCHAR(30);
    DECLARE v_msg        VARCHAR(255);

    SELECT pharmacie_id, date_vente, ordonnance_id
      INTO v_pharmacie, v_date_vente, v_ordonnance
    FROM vente WHERE vente_id = NEW.vente_id;

    SELECT l.produit_id, l.numero_lot, l.date_peremption, p.sur_ordonnance
      INTO v_produit, v_numero, v_peremp, v_sur_ord
    FROM lot l JOIN produit p ON p.produit_id = l.produit_id
    WHERE l.lot_id = NEW.lot_id;

    -- RG13 : interdiction de vendre un lot périmé
    IF v_peremp <= DATE(v_date_vente) THEN
        SET v_msg = CONCAT('RG13 : lot ', v_numero, ' périmé depuis le ', v_peremp, ', vente interdite');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- RG14 : produit soumis à prescription => vente sur ordonnance
    IF v_sur_ord AND v_ordonnance IS NULL THEN
        SET v_msg = CONCAT('RG14 : le produit ', v_produit, ' exige une ordonnance');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- RG16 : verrouillage de la ligne de stock (évite que deux comptoirs vendent
    --        en même temps le dernier exemplaire) et contrôle de la quantité
    SELECT COALESCE(SUM(quantite), 0) INTO v_stock
    FROM stock_lot
    WHERE pharmacie_id = v_pharmacie AND lot_id = NEW.lot_id
    FOR UPDATE;

    IF v_stock < NEW.quantite THEN
        SET v_msg = CONCAT('RG16 : stock insuffisant pour le lot ', v_numero,
                           ' (disponible : ', v_stock, ', demandé : ', NEW.quantite, ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- RG15 : FEFO — aucun autre lot du même produit, non périmé, en stock dans
    --        la même officine, ne doit périmer avant celui-ci
    SET v_plus_ancien = (
        SELECT l.numero_lot
        FROM lot l JOIN stock_lot s ON s.lot_id = l.lot_id
        WHERE s.pharmacie_id = v_pharmacie
          AND l.produit_id = v_produit
          AND l.lot_id <> NEW.lot_id
          AND s.quantite > 0
          AND l.date_peremption > DATE(v_date_vente)
          AND l.date_peremption < v_peremp
        ORDER BY l.date_peremption
        LIMIT 1);

    IF v_plus_ancien IS NOT NULL THEN
        SET v_msg = CONCAT('RG15 : FEFO non respecté, le lot ', v_plus_ancien,
                           ' périme avant le lot ', v_numero);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
END$$

-- RG16 (suite) — Toute vente diminue le stock du lot
CREATE TRIGGER trg_ligne_vente_ai
AFTER INSERT ON ligne_vente
FOR EACH ROW
BEGIN
    UPDATE stock_lot s
    JOIN vente v ON v.pharmacie_id = s.pharmacie_id
       SET s.quantite = s.quantite - NEW.quantite
     WHERE v.vente_id = NEW.vente_id
       AND s.lot_id = NEW.lot_id;
END$$

-- ---------------------------------------------------------------------
-- RG17 — Transfert : lot non périmé, en stock ; sortie du stock source à l'envoi
-- ---------------------------------------------------------------------
CREATE TRIGGER trg_transfert_ai
AFTER INSERT ON transfert
FOR EACH ROW
BEGIN
    DECLARE v_peremp DATE;
    DECLARE v_msg    VARCHAR(255);

    SELECT date_peremption INTO v_peremp FROM lot WHERE lot_id = NEW.lot_id;
    IF v_peremp <= DATE(NEW.date_envoi) THEN
        SET v_msg = CONCAT('RG17 : transfert d''un lot périmé interdit (lot ', NEW.lot_id, ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM stock_lot
                   WHERE pharmacie_id = NEW.pharmacie_source AND lot_id = NEW.lot_id) THEN
        SET v_msg = CONCAT('RG17 : le lot ', NEW.lot_id, ' n''est pas en stock dans l''officine ',
                           NEW.pharmacie_source);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- une quantité insuffisante est bloquée par ck_stock_positif (quantite >= 0)
    UPDATE stock_lot SET quantite = quantite - NEW.quantite
     WHERE pharmacie_id = NEW.pharmacie_source AND lot_id = NEW.lot_id;
END$$

-- RG18 — Cycle de vie : EN_TRANSIT -> RECU (entrée en stock destination)
--                       EN_TRANSIT -> ANNULE (retour au stock source)
CREATE TRIGGER trg_transfert_au
AFTER UPDATE ON transfert
FOR EACH ROW
BEGIN
    DECLARE v_msg VARCHAR(255);

    IF OLD.statut = 'EN_TRANSIT' AND NEW.statut = 'RECU' THEN
        INSERT INTO stock_lot (pharmacie_id, lot_id, quantite)
        VALUES (NEW.pharmacie_dest, NEW.lot_id, NEW.quantite)
        ON DUPLICATE KEY UPDATE quantite = quantite + NEW.quantite;

    ELSEIF OLD.statut = 'EN_TRANSIT' AND NEW.statut = 'ANNULE' THEN
        UPDATE stock_lot SET quantite = quantite + NEW.quantite
         WHERE pharmacie_id = NEW.pharmacie_source AND lot_id = NEW.lot_id;

    ELSEIF OLD.statut <> NEW.statut THEN
        SET v_msg = CONCAT('RG18 : transition de statut interdite (', OLD.statut, ' -> ', NEW.statut, ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
END$$

-- ---------------------------------------------------------------------
-- Procédure de vente FEFO : le comptoir demande un PRODUIT et une quantité,
-- la base choisit elle-même les lots (premier périmé, premier sorti).
-- À appeler dans une transaction : START TRANSACTION; ... CALL ...; COMMIT;
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_vendre_produit(IN p_vente_id INT, IN p_produit_id INT, IN p_quantite INT)
BEGIN
    DECLARE v_reste INT DEFAULT p_quantite;
    DECLARE v_prix  DECIMAL(10,2);
    DECLARE v_pharm SMALLINT;
    DECLARE v_date  DATE;
    DECLARE v_total INT;
    DECLARE v_lot   INT;
    DECLARE v_dispo INT;
    DECLARE v_q     INT;
    DECLARE v_msg   VARCHAR(255);

    SELECT pharmacie_id, DATE(date_vente) INTO v_pharm, v_date FROM vente WHERE vente_id = p_vente_id;
    SELECT prix_public INTO v_prix FROM produit WHERE produit_id = p_produit_id;

    IF EXISTS (SELECT 1 FROM ligne_vente lv JOIN lot l ON l.lot_id = lv.lot_id
               WHERE lv.vente_id = p_vente_id AND l.produit_id = p_produit_id) THEN
        SET v_msg = CONCAT('Le produit ', p_produit_id, ' figure déjà dans la vente ', p_vente_id);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    SET v_total = (SELECT COALESCE(SUM(s.quantite), 0)
                   FROM stock_lot s JOIN lot l ON l.lot_id = s.lot_id
                   WHERE s.pharmacie_id = v_pharm AND l.produit_id = p_produit_id
                     AND l.date_peremption > v_date);
    IF v_total < p_quantite THEN
        SET v_msg = CONCAT('Stock insuffisant pour le produit ', p_produit_id,
                           ' (disponible : ', v_total, ', demandé : ', p_quantite, ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    WHILE v_reste > 0 DO
        SET v_lot = NULL;
        -- lot non périmé qui périme le plus tôt, verrouillé jusqu'à la fin de la transaction
        SELECT s.lot_id, s.quantite INTO v_lot, v_dispo
        FROM stock_lot s JOIN lot l ON l.lot_id = s.lot_id
        WHERE s.pharmacie_id = v_pharm AND l.produit_id = p_produit_id
          AND s.quantite > 0 AND l.date_peremption > v_date
        ORDER BY l.date_peremption, l.lot_id
        LIMIT 1
        FOR UPDATE;

        IF v_lot IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Stock devenu insuffisant pendant la vente';
        END IF;

        SET v_q = LEAST(v_reste, v_dispo);
        INSERT INTO ligne_vente (vente_id, lot_id, quantite, prix_unitaire)
        VALUES (p_vente_id, v_lot, v_q, v_prix);
        SET v_reste = v_reste - v_q;
    END WHILE;
END$$

-- ---------------------------------------------------------------------
-- Rappel de lot : enregistre l'alerte et renvoie l'état du lot dans le réseau
-- (en MySQL, une fonction ne peut pas renvoyer une table : c'est une procédure
--  qui renvoie un jeu de résultats)
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_rappel_lot(IN p_lot_id INT, IN p_origine VARCHAR(80),
                               IN p_motif VARCHAR(300), IN p_employe_id INT)
BEGIN
    INSERT INTO rappel_lot (lot_id, origine, motif, employe_id)
    VALUES (p_lot_id, p_origine, p_motif, p_employe_id);

    -- 1) quantités encore en stock, par officine (à bloquer)
    (SELECT 'STOCK' AS type_ligne, ph.nom AS pharmacie, s.quantite,
            s.date_maj AS date_operation, NULL AS patient, NULL AS telephone
     FROM stock_lot s JOIN pharmacie ph ON ph.pharmacie_id = s.pharmacie_id
     WHERE s.lot_id = p_lot_id AND s.quantite > 0)
    UNION ALL
    -- 2) quantités en cours de transfert
    (SELECT 'EN_TRANSIT', ph.nom, t.quantite, t.date_envoi, NULL, NULL
     FROM transfert t JOIN pharmacie ph ON ph.pharmacie_id = t.pharmacie_dest
     WHERE t.lot_id = p_lot_id AND t.statut = 'EN_TRANSIT')
    UNION ALL
    -- 3) ventes déjà réalisées : patients à contacter (si identifiés)
    (SELECT 'VENTE', ph.nom, lv.quantite, v.date_vente,
            IF(pa.patient_id IS NULL, 'Vente anonyme',
               CONCAT(pa.nom, ' ', COALESCE(pa.prenom, ''))),
            pa.telephone
     FROM ligne_vente lv
     JOIN vente v      ON v.vente_id = lv.vente_id AND v.statut = 'VALIDEE'
     JOIN pharmacie ph ON ph.pharmacie_id = v.pharmacie_id
     LEFT JOIN patient pa ON pa.patient_id = v.patient_id
     WHERE lv.lot_id = p_lot_id)
    ORDER BY type_ligne, pharmacie;
END$$

DELIMITER ;

-- ---------------------------------------------------------------------
-- VUES
-- ---------------------------------------------------------------------

-- Stock consolidé par officine et par produit (lots non périmés)
CREATE OR REPLACE VIEW v_stock_produit AS
SELECT s.pharmacie_id, l.produit_id,
       SUM(s.quantite)        AS quantite,
       MIN(l.date_peremption) AS prochaine_peremption
FROM stock_lot s JOIN lot l ON l.lot_id = s.lot_id
WHERE s.quantite > 0 AND l.date_peremption > CURDATE()
GROUP BY s.pharmacie_id, l.produit_id;

-- Alertes : péremption sous 90 jours et stock sous le seuil minimal
CREATE OR REPLACE VIEW v_alertes AS
SELECT 'PEREMPTION_90J' AS type_alerte, ph.nom AS pharmacie, p.nom_commercial AS produit,
       l.numero_lot, s.quantite, l.date_peremption,
       DATEDIFF(l.date_peremption, CURDATE()) AS jours_restants
FROM stock_lot s
JOIN lot l        ON l.lot_id = s.lot_id
JOIN produit p    ON p.produit_id = l.produit_id
JOIN pharmacie ph ON ph.pharmacie_id = s.pharmacie_id
WHERE s.quantite > 0
  AND l.date_peremption BETWEEN CURDATE() AND CURDATE() + INTERVAL 90 DAY
UNION ALL
SELECT 'SOUS_SEUIL', ph.nom, p.nom_commercial, NULL, COALESCE(v.quantite, 0), NULL, NULL
FROM seuil_stock ss
JOIN pharmacie ph ON ph.pharmacie_id = ss.pharmacie_id
JOIN produit p    ON p.produit_id = ss.produit_id
LEFT JOIN v_stock_produit v ON v.pharmacie_id = ss.pharmacie_id AND v.produit_id = ss.produit_id
WHERE COALESCE(v.quantite, 0) < ss.seuil_min;

-- Historique complet des mouvements d'un lot (traçabilité fournisseur -> patient)
CREATE OR REPLACE VIEW v_mouvements_lot AS
SELECT lr.lot_id, r.date_reception AS date_mvt, 'RECEPTION' AS type_mvt,
       c.pharmacie_id, lr.quantite AS quantite, f.raison_sociale AS tiers
FROM ligne_reception lr
JOIN reception r   ON r.reception_id = lr.reception_id
JOIN commande c    ON c.commande_id = r.commande_id
JOIN fournisseur f ON f.fournisseur_id = c.fournisseur_id
UNION ALL
SELECT lv.lot_id, v.date_vente, 'VENTE', v.pharmacie_id, -lv.quantite,
       IF(v.patient_id IS NULL, 'Anonyme', CONCAT('Patient #', v.patient_id))
FROM ligne_vente lv JOIN vente v ON v.vente_id = lv.vente_id
UNION ALL
SELECT t.lot_id, t.date_envoi, 'TRANSFERT_SORTIE', t.pharmacie_source, -t.quantite,
       CONCAT('Vers officine #', t.pharmacie_dest)
FROM transfert t WHERE t.statut <> 'ANNULE'
UNION ALL
SELECT t.lot_id, t.date_reception, 'TRANSFERT_ENTREE', t.pharmacie_dest, t.quantite,
       CONCAT('Depuis officine #', t.pharmacie_source)
FROM transfert t WHERE t.statut = 'RECU';
