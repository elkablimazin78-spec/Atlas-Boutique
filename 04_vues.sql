/* ============================================================================
   04_vues.sql : vues du schéma api (5 vues, aucune ne contient SELECT *)
   Prérequis : 02_tables.sql exécuté (03_index.sql recommandé).
   Rejouable : oui (CREATE OR ALTER).
   Les vues sont dans le schéma api : les rôles et le compte applicatif y auront
   SELECT sans aucun droit sur dbo. Le chaînage de propriétés (même propriétaire
   dbo pour api et dbo) permet à la vue de lire les tables.
   Définitions retenues :
     - vente (CA) = commande non annulée, comptée à la date de la commande ;
     - encaissement net = encaissements validés moins remboursements validés
       (la date de trésorerie est date_reglement) ;
     - stock en alerte = stock_disponible strictement inférieur à seuil_alerte (RG-21).
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
GO

-- 1) Catalogue visible par le site : produits et catégories actifs, prix TTC calculé
CREATE OR ALTER VIEW api.v_catalogue_actif
AS
SELECT  p.produit_id,
        p.sku,
        p.designation,
        c.categorie_id,
        c.code    AS categorie_code,
        c.libelle AS categorie_libelle,
        p.prix_ht_actuel,
        p.taux_tva_actuel,
        CONVERT(DECIMAL(12,2), ROUND(p.prix_ht_actuel * (1 + p.taux_tva_actuel / 100.0), 2)) AS prix_ttc_actuel,
        p.stock_disponible,
        CONVERT(BIT, CASE WHEN p.stock_disponible > 0 THEN 1 ELSE 0 END) AS en_stock
FROM    dbo.Produit   AS p
JOIN    dbo.Categorie AS c ON c.categorie_id = p.categorie_id
WHERE   p.est_actif = 1
  AND   c.est_actif = 1;
GO

-- 2) Solde de chaque commande : total des lignes, encaissé net, reste à payer (RG-15, RG-19)
CREATE OR ALTER VIEW api.v_commande_solde
AS
SELECT  c.commande_id,
        c.numero_commande,
        c.client_id,
        c.date_commande,
        c.statut_commande,
        l.nb_lignes,
        l.total_ht,
        l.total_ttc,
        p.encaisse_valide,
        p.rembourse_valide,
        p.encaisse_valide - p.rembourse_valide                AS encaisse_net,
        l.total_ttc - (p.encaisse_valide - p.rembourse_valide) AS reste_a_payer
FROM    dbo.Commande AS c
OUTER APPLY (SELECT COUNT(*)                         AS nb_lignes,
                    COALESCE(SUM(lc.montant_ht),  0) AS total_ht,
                    COALESCE(SUM(lc.montant_ttc), 0) AS total_ttc
             FROM   dbo.LigneCommande AS lc
             WHERE  lc.commande_id = c.commande_id) AS l
OUTER APPLY (SELECT COALESCE(SUM(CASE WHEN pa.type_operation = 'Encaissement'  THEN pa.montant END), 0) AS encaisse_valide,
                    COALESCE(SUM(CASE WHEN pa.type_operation = 'Remboursement' THEN pa.montant END), 0) AS rembourse_valide
             FROM   dbo.Paiement AS pa
             WHERE  pa.commande_id = c.commande_id
               AND  pa.statut_paiement = 'Valide') AS p;
GO

-- 3) Produits à réapprovisionner (RG-21)
CREATE OR ALTER VIEW api.v_stock_alerte
AS
SELECT  p.produit_id,
        p.sku,
        p.designation,
        c.libelle AS categorie_libelle,
        p.stock_disponible,
        p.seuil_alerte,
        p.seuil_alerte - p.stock_disponible AS manque
FROM    dbo.Produit   AS p
JOIN    dbo.Categorie AS c ON c.categorie_id = p.categorie_id
WHERE   p.est_actif = 1
  AND   p.stock_disponible < p.seuil_alerte;
GO

-- 4) Chiffre d'affaires par mois et par catégorie (commandes non annulées)
CREATE OR ALTER VIEW api.v_ventes_mensuelles_categorie
AS
SELECT  DATEFROMPARTS(YEAR(c.date_commande), MONTH(c.date_commande), 1) AS mois,
        cat.categorie_id,
        cat.code    AS categorie_code,
        cat.libelle AS categorie_libelle,
        COUNT(DISTINCT c.commande_id) AS nb_commandes,
        SUM(lc.quantite)              AS quantite_vendue,
        SUM(lc.montant_ht)            AS ca_ht,
        SUM(lc.montant_ttc)           AS ca_ttc
FROM    dbo.Commande       AS c
JOIN    dbo.LigneCommande  AS lc  ON lc.commande_id   = c.commande_id
JOIN    dbo.Produit        AS p   ON p.produit_id     = lc.produit_id
JOIN    dbo.Categorie      AS cat ON cat.categorie_id = p.categorie_id
WHERE   c.statut_commande <> 'Annulee'
GROUP BY DATEFROMPARTS(YEAR(c.date_commande), MONTH(c.date_commande), 1),
         cat.categorie_id, cat.code, cat.libelle;
GO

-- 5) Délai commande → réception par transporteur (colis reçus uniquement)
CREATE OR ALTER VIEW api.v_delai_livraison_transporteur
AS
SELECT  l.transporteur,
        COUNT(*) AS nb_colis_recus,
        CONVERT(DECIMAL(10,2), AVG(DATEDIFF(MINUTE, c.date_commande, l.date_reception) / 1440.0)) AS delai_moyen_jours,
        CONVERT(DECIMAL(10,2), MIN(DATEDIFF(MINUTE, c.date_commande, l.date_reception) / 1440.0)) AS delai_min_jours,
        CONVERT(DECIMAL(10,2), MAX(DATEDIFF(MINUTE, c.date_commande, l.date_reception) / 1440.0)) AS delai_max_jours
FROM    dbo.Livraison AS l
JOIN    dbo.Commande  AS c ON c.commande_id = l.commande_id
WHERE   l.statut_livraison = 'Recue'
GROUP BY l.transporteur;
GO

-- ------------------------------------------------------------ Vérifications
-- 1) Les 5 vues du schéma api
SELECT SCHEMA_NAME(schema_id) AS schema_name, name AS vue FROM sys.views WHERE schema_id = SCHEMA_ID(N'api') ORDER BY name;

-- 2) Aucune vue ne doit contenir SELECT * : doit renvoyer 0 ligne
SELECT OBJECT_NAME(m.object_id) AS vue_avec_select_etoile
FROM sys.sql_modules AS m
JOIN sys.views AS v ON v.object_id = m.object_id
WHERE REPLACE(m.definition, ' ', '') LIKE N'%SELECT*%' OR REPLACE(m.definition, ' ', '') LIKE N'%,*%';
GO
