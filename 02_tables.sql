/* ============================================================================
   02_tables.sql : les 11 tables d'AtlasBoutique (MPD, livrable 2)
   Prérequis : 00_database.sql et 01_schemas.sql exécutés.
   Rejouable : oui (suppression des tables dans l'ordre inverse des dépendances).
   Conventions : PK_, FK_, UQ_, CK_, DF_, UX_ + nom de table ; toutes les
   contraintes sont nommées. Les index sur clés étrangères sont dans 03_index.sql.
   Devise MAD (H-01), horodatage UTC en DATETIME2(3) (H-02).
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;   -- requis pour l'index filtré et les colonnes calculées
SET ANSI_NULLS ON;

-- ---------------------------------------------------------------- nettoyage
DROP TABLE IF EXISTS dbo.MouvementStock;
DROP TABLE IF EXISTS dbo.Paiement;
DROP TABLE IF EXISTS dbo.Livraison;
DROP TABLE IF EXISTS dbo.HistoriqueStatutCommande;
DROP TABLE IF EXISTS dbo.LigneCommande;
DROP TABLE IF EXISTS dbo.Commande;
DROP TABLE IF EXISTS dbo.HistoriquePrixProduit;
DROP TABLE IF EXISTS dbo.Produit;
DROP TABLE IF EXISTS dbo.Categorie;
DROP TABLE IF EXISTS dbo.Adresse;
DROP TABLE IF EXISTS dbo.Client;
GO

-- ================================================================ FG_REF
-- Client (RG-01, RG-22)
CREATE TABLE dbo.Client
(
    client_id      INT IDENTITY(1,1) NOT NULL,
    email          NVARCHAR(254)     NOT NULL,
    nom            NVARCHAR(80)      NOT NULL,
    prenom         NVARCHAR(80)      NOT NULL,
    telephone      VARCHAR(20)       NULL,
    statut_compte  VARCHAR(10)       NOT NULL CONSTRAINT DF_Client_statut DEFAULT ('Actif'),
    date_creation  DATETIME2(3)      NOT NULL CONSTRAINT DF_Client_date   DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Client PRIMARY KEY CLUSTERED (client_id) ON FG_REF,
    CONSTRAINT UQ_Client_email UNIQUE (email) ON FG_REF,   -- collation CI : unicité sans tenir compte de la casse
    CONSTRAINT CK_Client_statut CHECK (statut_compte IN ('Actif', 'Suspendu', 'Inactif')),
    CONSTRAINT CK_Client_email_format CHECK (email LIKE '%_@_%._%' AND email NOT LIKE '% %')
) ON FG_REF;
GO

-- Adresse (RG-02, RG-13) : UQ (adresse_id, client_id) sert de cible aux FK composites de Commande
CREATE TABLE dbo.Adresse
(
    adresse_id     INT IDENTITY(1,1) NOT NULL,
    client_id      INT               NOT NULL,
    ligne1         NVARCHAR(120)     NOT NULL,
    ligne2         NVARCHAR(120)     NULL,
    code_postal    VARCHAR(10)       NOT NULL,
    ville          NVARCHAR(80)      NOT NULL,
    pays           NVARCHAR(60)      NOT NULL,
    est_defaut     BIT               NOT NULL CONSTRAINT DF_Adresse_defaut DEFAULT (0),
    date_creation  DATETIME2(3)      NOT NULL CONSTRAINT DF_Adresse_date   DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Adresse PRIMARY KEY CLUSTERED (adresse_id) ON FG_REF,
    CONSTRAINT FK_Adresse_Client FOREIGN KEY (client_id) REFERENCES dbo.Client (client_id),
    CONSTRAINT UQ_Adresse_id_client UNIQUE (adresse_id, client_id) ON FG_REF
) ON FG_REF;
GO

-- Une seule adresse par défaut par client
CREATE UNIQUE NONCLUSTERED INDEX UX_Adresse_defaut
    ON dbo.Adresse (client_id)
    WHERE est_defaut = 1
    ON FG_REF;
GO

-- Categorie (RG-03, RG-23) : le cycle indirect est bloqué par trigger (07_triggers.sql)
CREATE TABLE dbo.Categorie
(
    categorie_id        INT IDENTITY(1,1) NOT NULL,
    parent_categorie_id INT               NULL,
    code                VARCHAR(30)       NOT NULL,
    libelle             NVARCHAR(100)     NOT NULL,
    est_actif           BIT               NOT NULL CONSTRAINT DF_Categorie_actif DEFAULT (1),
    CONSTRAINT PK_Categorie PRIMARY KEY CLUSTERED (categorie_id) ON FG_REF,
    CONSTRAINT FK_Categorie_parent FOREIGN KEY (parent_categorie_id) REFERENCES dbo.Categorie (categorie_id),
    CONSTRAINT UQ_Categorie_code UNIQUE (code) ON FG_REF,
    CONSTRAINT CK_Categorie_pas_auto_parent CHECK (parent_categorie_id IS NULL OR parent_categorie_id <> categorie_id)
) ON FG_REF;
GO

-- Produit (RG-04, RG-06, RG-14, RG-21)
CREATE TABLE dbo.Produit
(
    produit_id       INT IDENTITY(1,1) NOT NULL,
    categorie_id     INT               NOT NULL,
    sku              VARCHAR(40)       NOT NULL,
    designation      NVARCHAR(150)     NOT NULL,
    prix_ht_actuel   DECIMAL(12,2)     NOT NULL,
    taux_tva_actuel  DECIMAL(5,2)      NOT NULL,
    stock_disponible INT               NOT NULL CONSTRAINT DF_Produit_stock DEFAULT (0),
    seuil_alerte     INT               NOT NULL CONSTRAINT DF_Produit_seuil DEFAULT (0),
    est_actif        BIT               NOT NULL CONSTRAINT DF_Produit_actif DEFAULT (1),
    date_maj         DATETIME2(3)      NOT NULL CONSTRAINT DF_Produit_maj   DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Produit PRIMARY KEY CLUSTERED (produit_id) ON FG_REF,
    CONSTRAINT FK_Produit_Categorie FOREIGN KEY (categorie_id) REFERENCES dbo.Categorie (categorie_id),
    CONSTRAINT UQ_Produit_sku UNIQUE (sku) ON FG_REF,
    CONSTRAINT CK_Produit_prix_ht CHECK (prix_ht_actuel >= 0),
    CONSTRAINT CK_Produit_tva     CHECK (taux_tva_actuel BETWEEN 0 AND 100),
    CONSTRAINT CK_Produit_stock   CHECK (stock_disponible >= 0),   -- RG-06 : jamais négatif
    CONSTRAINT CK_Produit_seuil   CHECK (seuil_alerte >= 0)
) ON FG_REF;
GO

-- ================================================================ FG_DATA
-- Commande (RG-05, RG-07, RG-13, RG-20, RG-22)
-- Les FK composites garantissent que les deux adresses appartiennent au client de la commande.
CREATE TABLE dbo.Commande
(
    commande_id            BIGINT IDENTITY(1,1) NOT NULL,
    client_id              INT           NOT NULL,
    adresse_livraison_id   INT           NOT NULL,
    adresse_facturation_id INT           NOT NULL,
    numero_commande        VARCHAR(20)   NOT NULL,
    date_commande          DATETIME2(3)  NOT NULL CONSTRAINT DF_Commande_date   DEFAULT (SYSUTCDATETIME()),
    statut_commande        VARCHAR(12)   NOT NULL CONSTRAINT DF_Commande_statut DEFAULT ('EnAttente'),
    remboursement_requis   BIT           NOT NULL CONSTRAINT DF_Commande_remb   DEFAULT (0),
    -- instantané de l'adresse de livraison (RG-13)
    snap_liv_ligne1        NVARCHAR(120) NOT NULL,
    snap_liv_ligne2        NVARCHAR(120) NULL,
    snap_liv_code_postal   VARCHAR(10)   NOT NULL,
    snap_liv_ville         NVARCHAR(80)  NOT NULL,
    snap_liv_pays          NVARCHAR(60)  NOT NULL,
    -- instantané de l'adresse de facturation (RG-13)
    snap_fact_ligne1       NVARCHAR(120) NOT NULL,
    snap_fact_ligne2       NVARCHAR(120) NULL,
    snap_fact_code_postal  VARCHAR(10)   NOT NULL,
    snap_fact_ville        NVARCHAR(80)  NOT NULL,
    snap_fact_pays         NVARCHAR(60)  NOT NULL,
    CONSTRAINT PK_Commande PRIMARY KEY CLUSTERED (commande_id) ON FG_DATA,
    CONSTRAINT UQ_Commande_numero UNIQUE (numero_commande) ON FG_DATA,
    CONSTRAINT CK_Commande_statut CHECK (statut_commande IN ('EnAttente', 'Payee', 'Preparee', 'Expediee', 'Livree', 'Annulee')),
    CONSTRAINT FK_Commande_Client FOREIGN KEY (client_id) REFERENCES dbo.Client (client_id),
    CONSTRAINT FK_Commande_AdrLivraison   FOREIGN KEY (adresse_livraison_id,   client_id) REFERENCES dbo.Adresse (adresse_id, client_id),
    CONSTRAINT FK_Commande_AdrFacturation FOREIGN KEY (adresse_facturation_id, client_id) REFERENCES dbo.Adresse (adresse_id, client_id)
) ON FG_DATA;
GO

-- LigneCommande (RG-05, RG-14) : prix et TVA figés ; montants en colonnes calculées PERSISTED
CREATE TABLE dbo.LigneCommande
(
    ligne_commande_id BIGINT IDENTITY(1,1) NOT NULL,
    commande_id       BIGINT        NOT NULL,
    produit_id        INT           NOT NULL,
    quantite          INT           NOT NULL,
    prix_unitaire_ht  DECIMAL(12,2) NOT NULL,
    taux_tva          DECIMAL(5,2)  NOT NULL,
    montant_ht  AS CONVERT(DECIMAL(12,2), quantite * prix_unitaire_ht) PERSISTED,
    montant_ttc AS CONVERT(DECIMAL(12,2), ROUND(quantite * prix_unitaire_ht * (1 + taux_tva / 100.0), 2)) PERSISTED,
    CONSTRAINT PK_LigneCommande PRIMARY KEY CLUSTERED (ligne_commande_id) ON FG_DATA,
    CONSTRAINT UQ_LigneCmd_cmd_prod UNIQUE (commande_id, produit_id) ON FG_DATA,
    CONSTRAINT FK_LigneCmd_Commande FOREIGN KEY (commande_id) REFERENCES dbo.Commande (commande_id),
    CONSTRAINT FK_LigneCmd_Produit  FOREIGN KEY (produit_id)  REFERENCES dbo.Produit (produit_id),
    CONSTRAINT CK_LigneCmd_qte  CHECK (quantite > 0),
    CONSTRAINT CK_LigneCmd_prix CHECK (prix_unitaire_ht >= 0),
    CONSTRAINT CK_LigneCmd_tva  CHECK (taux_tva BETWEEN 0 AND 100)
) ON FG_DATA;
GO

-- Paiement (RG-08, RG-09, RG-18, RG-19) : aucun numéro de carte, uniquement la référence PSP
CREATE TABLE dbo.Paiement
(
    paiement_id           BIGINT IDENTITY(1,1) NOT NULL,
    commande_id           BIGINT        NOT NULL,
    type_operation        VARCHAR(14)   NOT NULL,
    statut_paiement       VARCHAR(10)   NOT NULL,
    fournisseur_psp       VARCHAR(40)   NOT NULL,
    reference_transaction NVARCHAR(120) NOT NULL,
    montant               DECIMAL(12,2) NOT NULL,
    date_operation        DATETIME2(3)  NOT NULL CONSTRAINT DF_Paiement_date   DEFAULT (SYSUTCDATETIME()),
    date_reglement        DATETIME2(3)  NULL,
    auteur                NVARCHAR(128) NOT NULL CONSTRAINT DF_Paiement_auteur DEFAULT (SUSER_SNAME()),
    CONSTRAINT PK_Paiement PRIMARY KEY CLUSTERED (paiement_id) ON FG_DATA,
    CONSTRAINT UQ_Paiement_psp_ref UNIQUE (fournisseur_psp, reference_transaction) ON FG_DATA,
    CONSTRAINT FK_Paiement_Commande FOREIGN KEY (commande_id) REFERENCES dbo.Commande (commande_id),
    CONSTRAINT CK_Paiement_type    CHECK (type_operation IN ('Encaissement', 'Remboursement')),
    CONSTRAINT CK_Paiement_statut  CHECK (statut_paiement IN ('EnAttente', 'Valide', 'Refuse')),
    CONSTRAINT CK_Paiement_montant CHECK (montant > 0)
) ON FG_DATA;
GO

-- Livraison (RG-10, RG-17, RG-28, RG-29)
CREATE TABLE dbo.Livraison
(
    livraison_id     BIGINT IDENTITY(1,1) NOT NULL,
    commande_id      BIGINT        NOT NULL,
    transporteur     VARCHAR(60)   NOT NULL,
    numero_suivi     VARCHAR(60)   NOT NULL,
    statut_livraison VARCHAR(10)   NOT NULL CONSTRAINT DF_Livraison_statut DEFAULT ('Expediee'),
    date_expedition  DATETIME2(3)  NOT NULL CONSTRAINT DF_Livraison_exp    DEFAULT (SYSUTCDATETIME()),
    date_reception   DATETIME2(3)  NULL,
    auteur           NVARCHAR(128) NOT NULL CONSTRAINT DF_Livraison_auteur DEFAULT (SUSER_SNAME()),
    CONSTRAINT PK_Livraison PRIMARY KEY CLUSTERED (livraison_id) ON FG_DATA,
    CONSTRAINT UQ_Livraison_trp_suivi UNIQUE (transporteur, numero_suivi) ON FG_DATA,
    CONSTRAINT FK_Livraison_Commande FOREIGN KEY (commande_id) REFERENCES dbo.Commande (commande_id),
    CONSTRAINT CK_Livraison_statut CHECK (statut_livraison IN ('Expediee', 'Recue')),
    CONSTRAINT CK_Livraison_reception CHECK (
           (statut_livraison = 'Recue'    AND date_reception IS NOT NULL AND date_reception >= date_expedition)
        OR (statut_livraison = 'Expediee' AND date_reception IS NULL))
) ON FG_DATA;
GO

-- ================================================================ FG_HIST (ajout seul)
-- HistoriquePrixProduit (RG-11, RG-24, RG-25)
CREATE TABLE dbo.HistoriquePrixProduit
(
    hist_prix_id    BIGINT IDENTITY(1,1) NOT NULL,
    produit_id      INT           NOT NULL,
    ancien_prix_ht  DECIMAL(12,2) NOT NULL,
    nouveau_prix_ht DECIMAL(12,2) NOT NULL,
    date_effet      DATETIME2(3)  NOT NULL CONSTRAINT DF_HistPrix_date   DEFAULT (SYSUTCDATETIME()),
    auteur          NVARCHAR(128) NOT NULL CONSTRAINT DF_HistPrix_auteur DEFAULT (SUSER_SNAME()),
    CONSTRAINT PK_HistoriquePrixProduit PRIMARY KEY CLUSTERED (hist_prix_id) ON FG_HIST,
    CONSTRAINT FK_HistPrix_Produit FOREIGN KEY (produit_id) REFERENCES dbo.Produit (produit_id),
    CONSTRAINT CK_HistPrix_prix CHECK (ancien_prix_ht >= 0 AND nouveau_prix_ht >= 0)
) ON FG_HIST;
GO

-- HistoriqueStatutCommande (RG-07, RG-16, RG-24, RG-25)
CREATE TABLE dbo.HistoriqueStatutCommande
(
    hist_statut_id  BIGINT IDENTITY(1,1) NOT NULL,
    commande_id     BIGINT        NOT NULL,
    ancien_statut   VARCHAR(12)   NULL,   -- NULL uniquement à la création de la commande
    nouveau_statut  VARCHAR(12)   NOT NULL,
    date_changement DATETIME2(3)  NOT NULL CONSTRAINT DF_HistStatut_date   DEFAULT (SYSUTCDATETIME()),
    auteur          NVARCHAR(128) NOT NULL CONSTRAINT DF_HistStatut_auteur DEFAULT (SUSER_SNAME()),
    motif           NVARCHAR(200) NULL,
    CONSTRAINT PK_HistoriqueStatutCommande PRIMARY KEY CLUSTERED (hist_statut_id) ON FG_HIST,
    CONSTRAINT FK_HistStatut_Commande FOREIGN KEY (commande_id) REFERENCES dbo.Commande (commande_id),
    CONSTRAINT CK_HistStatut_valeurs CHECK (
           nouveau_statut IN ('EnAttente', 'Payee', 'Preparee', 'Expediee', 'Livree', 'Annulee')
       AND (ancien_statut IS NULL OR ancien_statut IN ('EnAttente', 'Payee', 'Preparee', 'Expediee', 'Livree', 'Annulee'))),
    CONSTRAINT CK_HistStatut_creation CHECK (ancien_statut IS NOT NULL OR nouveau_statut = 'EnAttente')
) ON FG_HIST;
GO

-- MouvementStock (RG-06, RG-12, RG-24, RG-26, RG-27)
CREATE TABLE dbo.MouvementStock
(
    mouvement_stock_id BIGINT IDENTITY(1,1) NOT NULL,
    produit_id         INT           NOT NULL,
    commande_id        BIGINT        NULL,   -- renseigné pour une réservation ou une restitution
    type_mouvement     VARCHAR(12)   NOT NULL,
    delta_quantite     INT           NOT NULL,
    date_mouvement     DATETIME2(3)  NOT NULL CONSTRAINT DF_Mvt_date   DEFAULT (SYSUTCDATETIME()),
    auteur             NVARCHAR(128) NOT NULL CONSTRAINT DF_Mvt_auteur DEFAULT (SUSER_SNAME()),
    CONSTRAINT PK_MouvementStock PRIMARY KEY CLUSTERED (mouvement_stock_id) ON FG_HIST,
    CONSTRAINT FK_Mvt_Produit  FOREIGN KEY (produit_id)  REFERENCES dbo.Produit (produit_id),
    CONSTRAINT FK_Mvt_Commande FOREIGN KEY (commande_id) REFERENCES dbo.Commande (commande_id),
    CONSTRAINT CK_Mvt_type CHECK (type_mouvement IN ('Reservation', 'Restitution', 'Reappro', 'Ajustement')),
    CONSTRAINT CK_Mvt_delta CHECK (
           (type_mouvement = 'Reservation' AND delta_quantite < 0)
        OR (type_mouvement IN ('Restitution', 'Reappro') AND delta_quantite > 0)
        OR (type_mouvement = 'Ajustement' AND delta_quantite <> 0))
) ON FG_HIST;
GO

-- ================================================================ Vérifications
-- 1) Les 11 tables et leur filegroup
SELECT ds.name AS filegroup, t.name AS table_name
FROM sys.tables AS t
JOIN sys.indexes AS i ON i.object_id = t.object_id AND i.index_id IN (0, 1)
JOIN sys.data_spaces AS ds ON ds.data_space_id = i.data_space_id
ORDER BY ds.name, t.name;

-- 2) Contraintes au nom généré par le système : doit renvoyer 0 ligne
SELECT name, OBJECT_NAME(parent_object_id) AS table_name
FROM sys.objects
WHERE type IN ('C', 'D', 'F', 'PK', 'UQ') AND is_ms_shipped = 0
  AND name LIKE '%[_][_]%[0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F]%';
GO
