-- =====================================================================
-- PharmaCam — Projet 3 : traçabilité des lots et gestion des péremptions
-- Fichier 01_schema.sql : création de la base (tables, contraintes, index)
-- SGBD : MySQL 8.0.16 ou plus récent (CHECK appliqués à partir de 8.0.16)
-- Exécution : mysql -u root -p < 01_schema.sql
--             (ou File > Open SQL Script puis Exécuter dans MySQL Workbench)
-- =====================================================================

DROP DATABASE IF EXISTS pharmacam;
CREATE DATABASE pharmacam CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE pharmacam;

-- ---------------------------------------------------------------------
-- 1. TABLES DE RÉFÉRENCE / PARAMÉTRAGE
-- ---------------------------------------------------------------------

CREATE TABLE dci (
    dci_id      INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
    libelle     VARCHAR(150) NOT NULL UNIQUE           -- ex. 'Paracétamol'
) ENGINE = InnoDB;

CREATE TABLE forme_galenique (
    forme_id    SMALLINT     NOT NULL AUTO_INCREMENT PRIMARY KEY,
    libelle     VARCHAR(60)  NOT NULL UNIQUE           -- ex. 'Comprimé', 'Sirop'
) ENGINE = InnoDB;

CREATE TABLE prescripteur (
    prescripteur_id INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    numero_ordre    VARCHAR(20) NOT NULL UNIQUE,        -- n° d'inscription à l'Ordre des médecins
    nom             VARCHAR(80) NOT NULL,
    prenom          VARCHAR(80),
    specialite      VARCHAR(80) NOT NULL DEFAULT 'Médecine générale',
    telephone       VARCHAR(20)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 2. TABLES MÉTIER
-- ---------------------------------------------------------------------

CREATE TABLE pharmacie (
    pharmacie_id   SMALLINT     NOT NULL AUTO_INCREMENT PRIMARY KEY,
    code           CHAR(5)      NOT NULL UNIQUE,        -- ex. 'PH-AK' (Akwa)
    nom            VARCHAR(100) NOT NULL UNIQUE,
    quartier       VARCHAR(60)  NOT NULL,                -- Akwa, Bonapriso, Deïdo...
    adresse        VARCHAR(200),
    telephone      VARCHAR(20),
    date_ouverture DATE         NOT NULL DEFAULT (CURRENT_DATE)
) ENGINE = InnoDB;

CREATE TABLE employe (
    employe_id    INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
    pharmacie_id  SMALLINT     NOT NULL,
    matricule     VARCHAR(12)  NOT NULL UNIQUE,
    nom           VARCHAR(80)  NOT NULL,
    prenom        VARCHAR(80),
    fonction      VARCHAR(20)  NOT NULL,
    date_embauche DATE         NOT NULL DEFAULT (CURRENT_DATE),
    actif         BOOLEAN      NOT NULL DEFAULT TRUE,
    CONSTRAINT ck_employe_fonction
        CHECK (fonction IN ('PHARMACIEN','PREPARATEUR','CAISSIER','GESTIONNAIRE')),
    CONSTRAINT fk_employe_pharmacie FOREIGN KEY (pharmacie_id) REFERENCES pharmacie(pharmacie_id)
) ENGINE = InnoDB;

CREATE TABLE fournisseur (
    fournisseur_id        INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
    raison_sociale        VARCHAR(120) NOT NULL UNIQUE,
    ville                 VARCHAR(60)  NOT NULL DEFAULT 'Douala',
    telephone             VARCHAR(20),
    email                 VARCHAR(120),
    delai_livraison_jours SMALLINT     NOT NULL DEFAULT 2,
    CONSTRAINT ck_fournisseur_email CHECK (email LIKE '%_@_%._%'),
    CONSTRAINT ck_fournisseur_delai CHECK (delai_livraison_jours >= 0)
) ENGINE = InnoDB;

CREATE TABLE produit (
    produit_id      INT           NOT NULL AUTO_INCREMENT PRIMARY KEY,
    code_cip        VARCHAR(13)   NOT NULL UNIQUE,      -- code d'identification de la présentation
    nom_commercial  VARCHAR(120)  NOT NULL,
    dci_id          INT           NOT NULL,
    forme_id        SMALLINT      NOT NULL,
    dosage          VARCHAR(40)   NOT NULL,             -- ex. '500 mg', '250 mg/5 ml'
    conditionnement VARCHAR(60)   NOT NULL,             -- ex. 'Boîte de 16 comprimés'
    prix_public     DECIMAL(10,2) NOT NULL,             -- FCFA
    sur_ordonnance  BOOLEAN       NOT NULL DEFAULT FALSE,
    actif           BOOLEAN       NOT NULL DEFAULT TRUE,
    CONSTRAINT uq_produit_presentation UNIQUE (nom_commercial, forme_id, dosage, conditionnement),
    CONSTRAINT ck_produit_prix CHECK (prix_public > 0),
    INDEX ix_produit_dci (dci_id),
    CONSTRAINT fk_produit_dci   FOREIGN KEY (dci_id)   REFERENCES dci(dci_id),
    CONSTRAINT fk_produit_forme FOREIGN KEY (forme_id) REFERENCES forme_galenique(forme_id)
) ENGINE = InnoDB;

-- Seuils de réapprovisionnement : paramétrage par officine et par produit
CREATE TABLE seuil_stock (
    pharmacie_id SMALLINT NOT NULL,
    produit_id   INT      NOT NULL,
    seuil_min    INT      NOT NULL,
    seuil_max    INT      NOT NULL,
    PRIMARY KEY (pharmacie_id, produit_id),
    CONSTRAINT ck_seuil_min CHECK (seuil_min >= 0),
    CONSTRAINT ck_seuil_max CHECK (seuil_max > seuil_min),
    CONSTRAINT fk_seuil_pharmacie FOREIGN KEY (pharmacie_id) REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_seuil_produit   FOREIGN KEY (produit_id)   REFERENCES produit(produit_id)
) ENGINE = InnoDB;

-- Un lot est défini par le fabricant : il est unique pour un produit donné,
-- quel que soit le fournisseur (grossiste) qui l'a livré.
CREATE TABLE lot (
    lot_id           INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    produit_id       INT         NOT NULL,
    numero_lot       VARCHAR(30) NOT NULL,
    date_fabrication DATE        NOT NULL,
    date_peremption  DATE        NOT NULL,
    CONSTRAINT uq_lot_produit_numero UNIQUE (produit_id, numero_lot),
    CONSTRAINT ck_lot_dates CHECK (date_peremption > date_fabrication),
    -- Index composite demandé par le sujet : FEFO et recherche des péremptions
    INDEX ix_lot_produit_peremption (produit_id, date_peremption),
    -- Lots périmant bientôt, tous produits confondus
    INDEX ix_lot_peremption (date_peremption),
    CONSTRAINT fk_lot_produit FOREIGN KEY (produit_id) REFERENCES produit(produit_id)
) ENGINE = InnoDB;

-- Stock courant d'un lot dans une officine (maintenu par déclencheurs)
CREATE TABLE stock_lot (
    pharmacie_id SMALLINT NOT NULL,
    lot_id       INT      NOT NULL,
    quantite     INT      NOT NULL DEFAULT 0,
    date_maj     DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (pharmacie_id, lot_id),
    CONSTRAINT ck_stock_positif CHECK (quantite >= 0),
    -- Rappel de lot : où se trouve le lot ? (la PK commence par pharmacie_id)
    INDEX ix_stock_lot_lot (lot_id),
    CONSTRAINT fk_stock_pharmacie FOREIGN KEY (pharmacie_id) REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_stock_lot       FOREIGN KEY (lot_id)       REFERENCES lot(lot_id)
) ENGINE = InnoDB;

CREATE TABLE commande (
    commande_id    INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    pharmacie_id   SMALLINT    NOT NULL,
    fournisseur_id INT         NOT NULL,
    employe_id     INT         NOT NULL,
    date_commande  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    statut         VARCHAR(12) NOT NULL DEFAULT 'ENVOYEE',
    CONSTRAINT ck_commande_statut
        CHECK (statut IN ('BROUILLON','ENVOYEE','PARTIELLE','RECUE','ANNULEE')),
    INDEX ix_commande_fournisseur (fournisseur_id),
    CONSTRAINT fk_commande_pharmacie   FOREIGN KEY (pharmacie_id)   REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_commande_fournisseur FOREIGN KEY (fournisseur_id) REFERENCES fournisseur(fournisseur_id),
    CONSTRAINT fk_commande_employe     FOREIGN KEY (employe_id)     REFERENCES employe(employe_id)
) ENGINE = InnoDB;

CREATE TABLE ligne_commande (
    commande_id       INT           NOT NULL,
    produit_id        INT           NOT NULL,
    quantite          INT           NOT NULL,
    prix_unitaire_neg DECIMAL(10,2) NOT NULL,
    PRIMARY KEY (commande_id, produit_id),
    CONSTRAINT ck_lc_quantite CHECK (quantite > 0),
    CONSTRAINT ck_lc_prix     CHECK (prix_unitaire_neg >= 0),
    CONSTRAINT fk_lc_commande FOREIGN KEY (commande_id) REFERENCES commande(commande_id) ON DELETE CASCADE,
    CONSTRAINT fk_lc_produit  FOREIGN KEY (produit_id)  REFERENCES produit(produit_id)
) ENGINE = InnoDB;

-- La pharmacie et le fournisseur d'une réception se déduisent de la commande
-- (pas de redondance : 3FN).
CREATE TABLE reception (
    reception_id   INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    commande_id    INT         NOT NULL,
    employe_id     INT         NOT NULL,
    numero_bl      VARCHAR(30) NOT NULL,                 -- n° du bon de livraison
    date_reception DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_reception_bl UNIQUE (commande_id, numero_bl),
    CONSTRAINT fk_reception_commande FOREIGN KEY (commande_id) REFERENCES commande(commande_id),
    CONSTRAINT fk_reception_employe  FOREIGN KEY (employe_id)  REFERENCES employe(employe_id)
) ENGINE = InnoDB;

CREATE TABLE ligne_reception (
    reception_id        INT           NOT NULL,
    lot_id              INT           NOT NULL,
    quantite            INT           NOT NULL,
    prix_achat_unitaire DECIMAL(10,2) NOT NULL,
    PRIMARY KEY (reception_id, lot_id),
    CONSTRAINT ck_lr_quantite CHECK (quantite > 0),
    CONSTRAINT ck_lr_prix     CHECK (prix_achat_unitaire >= 0),
    INDEX ix_ligne_reception_lot (lot_id),
    CONSTRAINT fk_lr_reception FOREIGN KEY (reception_id) REFERENCES reception(reception_id) ON DELETE CASCADE,
    CONSTRAINT fk_lr_lot       FOREIGN KEY (lot_id)       REFERENCES lot(lot_id)
) ENGINE = InnoDB;

-- Données fictives uniquement (aucun patient réel)
CREATE TABLE patient (
    patient_id     INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    nom            VARCHAR(80) NOT NULL,
    prenom         VARCHAR(80),
    sexe           CHAR(1),
    date_naissance DATE,
    telephone      VARCHAR(20),
    quartier       VARCHAR(60),
    date_creation  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT ck_patient_sexe CHECK (sexe IN ('M','F'))
) ENGINE = InnoDB;

CREATE TABLE ordonnance (
    ordonnance_id     INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
    patient_id        INT          NOT NULL,
    prescripteur_id   INT          NOT NULL,
    date_prescription DATE         NOT NULL,
    structure_sante   VARCHAR(120),                      -- hôpital / cabinet d'origine
    CONSTRAINT uq_ordonnance_patient UNIQUE (ordonnance_id, patient_id),  -- cible de la FK composite de vente
    INDEX ix_ordonnance_patient (patient_id),
    CONSTRAINT fk_ordonnance_patient      FOREIGN KEY (patient_id)      REFERENCES patient(patient_id),
    CONSTRAINT fk_ordonnance_prescripteur FOREIGN KEY (prescripteur_id) REFERENCES prescripteur(prescripteur_id)
) ENGINE = InnoDB;

CREATE TABLE vente (
    vente_id      INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    pharmacie_id  SMALLINT    NOT NULL,
    employe_id    INT         NOT NULL,
    patient_id    INT         NULL,                      -- NULL = vente anonyme
    ordonnance_id INT         NULL,
    date_vente    DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    mode_paiement VARCHAR(12) NOT NULL DEFAULT 'ESPECES',
    statut        VARCHAR(8)  NOT NULL DEFAULT 'VALIDEE',
    CONSTRAINT ck_vente_paiement CHECK (mode_paiement IN ('ESPECES','MOBILE_MONEY','CARTE','ASSURANCE')),
    CONSTRAINT ck_vente_statut   CHECK (statut IN ('VALIDEE','ANNULEE')),
    -- une vente sur ordonnance concerne obligatoirement le patient de l'ordonnance
    CONSTRAINT ck_vente_ordonnance_patient CHECK (ordonnance_id IS NULL OR patient_id IS NOT NULL),
    -- Ventes par pharmacie et par période
    INDEX ix_vente_pharmacie_date (pharmacie_id, date_vente),
    INDEX ix_vente_patient (patient_id),
    CONSTRAINT fk_vente_pharmacie  FOREIGN KEY (pharmacie_id) REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_vente_employe    FOREIGN KEY (employe_id)   REFERENCES employe(employe_id),
    CONSTRAINT fk_vente_patient    FOREIGN KEY (patient_id)   REFERENCES patient(patient_id),
    CONSTRAINT fk_vente_ordonnance FOREIGN KEY (ordonnance_id, patient_id)
                                   REFERENCES ordonnance(ordonnance_id, patient_id)
) ENGINE = InnoDB;

-- Une ligne de vente porte sur UN lot : c'est le maillon de la traçabilité
-- lot -> patient. Une vente de 3 boîtes réparties sur 2 lots = 2 lignes.
CREATE TABLE ligne_vente (
    vente_id      INT           NOT NULL,
    lot_id        INT           NOT NULL,
    quantite      INT           NOT NULL,
    prix_unitaire DECIMAL(10,2) NOT NULL,                -- prix au moment de la vente
    PRIMARY KEY (vente_id, lot_id),
    CONSTRAINT ck_lv_quantite CHECK (quantite > 0),
    CONSTRAINT ck_lv_prix     CHECK (prix_unitaire >= 0),
    -- Rappel de lot : à qui le lot a-t-il été vendu ?
    INDEX ix_ligne_vente_lot (lot_id),
    CONSTRAINT fk_lv_vente FOREIGN KEY (vente_id) REFERENCES vente(vente_id) ON DELETE CASCADE,
    CONSTRAINT fk_lv_lot   FOREIGN KEY (lot_id)   REFERENCES lot(lot_id)
) ENGINE = InnoDB;

CREATE TABLE transfert (
    transfert_id     INT         NOT NULL AUTO_INCREMENT PRIMARY KEY,
    lot_id           INT         NOT NULL,
    pharmacie_source SMALLINT    NOT NULL,
    pharmacie_dest   SMALLINT    NOT NULL,
    quantite         INT         NOT NULL,
    employe_id       INT         NOT NULL,
    date_envoi       DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    date_reception   DATETIME    NULL,
    statut           VARCHAR(10) NOT NULL DEFAULT 'EN_TRANSIT',
    CONSTRAINT ck_transfert_quantite CHECK (quantite > 0),
    CONSTRAINT ck_transfert_statut   CHECK (statut IN ('EN_TRANSIT','RECU','ANNULE')),
    CONSTRAINT ck_transfert_sites    CHECK (pharmacie_source <> pharmacie_dest),
    CONSTRAINT ck_transfert_recu     CHECK ((statut = 'RECU') = (date_reception IS NOT NULL)),
    CONSTRAINT ck_transfert_dates    CHECK (date_reception IS NULL OR date_reception >= date_envoi),
    INDEX ix_transfert_lot (lot_id),
    CONSTRAINT fk_transfert_lot     FOREIGN KEY (lot_id)           REFERENCES lot(lot_id),
    CONSTRAINT fk_transfert_source  FOREIGN KEY (pharmacie_source) REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_transfert_dest    FOREIGN KEY (pharmacie_dest)   REFERENCES pharmacie(pharmacie_id),
    CONSTRAINT fk_transfert_employe FOREIGN KEY (employe_id)       REFERENCES employe(employe_id)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 3. TABLE DE SUIVI (journal des rappels de lots)
-- ---------------------------------------------------------------------

CREATE TABLE rappel_lot (
    rappel_id    INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
    lot_id       INT          NOT NULL,
    date_alerte  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
    origine      VARCHAR(80)  NOT NULL,                  -- ex. 'Autorité de santé', 'Fabricant'
    motif        VARCHAR(300) NOT NULL,
    statut       VARCHAR(8)   NOT NULL DEFAULT 'OUVERT',
    employe_id   INT          NOT NULL,
    CONSTRAINT ck_rappel_statut CHECK (statut IN ('OUVERT','CLOS')),
    CONSTRAINT fk_rappel_lot     FOREIGN KEY (lot_id)     REFERENCES lot(lot_id),
    CONSTRAINT fk_rappel_employe FOREIGN KEY (employe_id) REFERENCES employe(employe_id)
) ENGINE = InnoDB;

-- Remarque : MySQL (InnoDB) crée automatiquement un index sur chaque clé
-- étrangère qui n'en a pas déjà ; les index nommés ci-dessus sont ceux qui
-- répondent à un besoin de requête précis (voir le dossier de conception, §7).
