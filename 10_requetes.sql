/* ============================================================================
   06_requetes.sql : 25 requêtes métier sur AtlasBoutique (étape 6)
   Prérequis : 02_tables, 03_index, 04_vues exécutés et 09_jeu_de_donnees chargé.
   Lecture seule : aucune requête ne modifie la base ; l'ordre d'exécution est libre.
   Rejouable : oui. Aucune requête ne contient SELECT *.
   Contenu : Q01 à Q17 = requêtes de base ; Q18 à Q25 = 8 requêtes avancées
             (2 CTE récursives, comparaison de périodes, classements, cumuls,
             part cumulée, moyenne mobile).

   CHOIX DE CONCEPTION (justification / alternative écartée)
   1) Définition du chiffre d'affaires : une VENTE est une commande non annulée,
      comptée à la date de la commande ; la TRÉSORERIE est l'encaissement net
      (encaissements validés moins remboursements validés) compté à date_reglement.
      Q20 met les deux côte à côte, comme l'exige le cahier des charges.
      Alternative écartée : ne compter que les commandes payées : elle confondrait vente
      et encaissement et ferait disparaître de la vente les commandes en attente.
   2) Les logiques réutilisées (catalogue actif, solde d'une commande, stock en
      alerte, ventes mensuelles par catégorie, délai de livraison) passent par les
      vues du schéma api. Alternative écartée : recopier ces jointures dans chaque
      requête : risque de dérive entre deux définitions du même indicateur.
   3) Comparaison de périodes, cumuls et classements par fonctions de fenêtre
      (LAG, RANK, SUM() OVER). Alternative écartée : auto-jointures ou sous-requêtes
      corrélées : plus longues à écrire et en coût quadratique sur 100 000 commandes.
   4) Arborescence des catégories par CTE récursive bornée par OPTION (MAXRECURSION 10).
      Alternative écartée : boucle WHILE ligne à ligne ; la borne protège aussi d'un
      éventuel cycle tant que le trigger RG-23 n'existe pas (07_triggers.sql).
   5) Le « trimestre » est le dernier trimestre civil COMPLET (calculé à partir de la
      date du serveur) ; le « mois précédent » est le dernier mois COMPLET.
      Alternative écartée : mois et trimestre en cours : incomplets, ils fausseraient
      toute comparaison d'évolution.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ############################ BLOC 1 : Q01 à Q06 ############################ */

-- Q01 : 20 premiers produits du catalogue actif, avec catégorie et prix TTC (vue api)
SELECT TOP (20) produit_id, sku, designation, categorie_libelle, prix_ht_actuel, prix_ttc_actuel, stock_disponible
FROM api.v_catalogue_actif
ORDER BY sku;
GO

-- Q02 : nombre de produits par catégorie (les catégories sans produit sont conservées)
SELECT c.categorie_id, c.code, c.libelle,
       COUNT(p.produit_id) AS nb_produits,
       SUM(CASE WHEN p.est_actif = 1 THEN 1 ELSE 0 END) AS nb_actifs
FROM dbo.Categorie AS c
LEFT JOIN dbo.Produit AS p ON p.categorie_id = c.categorie_id
GROUP BY c.categorie_id, c.code, c.libelle
ORDER BY nb_produits DESC, c.code;
GO

-- Q03 : répartition des clients par statut de compte (RG-22)
SELECT statut_compte,
       COUNT(*) AS nb_clients,
       CONVERT(DECIMAL(5,1), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER ()) AS pourcentage
FROM dbo.Client
GROUP BY statut_compte
ORDER BY nb_clients DESC;
GO

-- Q04 : commandes par statut, avec montant TTC total et moyen (vue api)
SELECT statut_commande,
       COUNT(*) AS nb_commandes,
       SUM(total_ttc) AS total_ttc,
       CONVERT(DECIMAL(12,2), AVG(total_ttc)) AS ttc_moyen
FROM api.v_commande_solde
GROUP BY statut_commande
ORDER BY nb_commandes DESC;
GO

-- Q05 : détail complet de la commande livrée la plus récente (lignes figées + solde)
DECLARE @cmd BIGINT = (SELECT MAX(commande_id) FROM dbo.Commande WHERE statut_commande = 'Livree');
SELECT c.numero_commande, c.date_commande, c.statut_commande, cl.email,
       p.sku, p.designation, lc.quantite, lc.prix_unitaire_ht, lc.taux_tva,
       lc.montant_ht, lc.montant_ttc, s.total_ttc, s.encaisse_net, s.reste_a_payer
FROM dbo.Commande       AS c
JOIN dbo.Client         AS cl ON cl.client_id   = c.client_id
JOIN dbo.LigneCommande  AS lc ON lc.commande_id = c.commande_id
JOIN dbo.Produit        AS p  ON p.produit_id   = lc.produit_id
JOIN api.v_commande_solde AS s ON s.commande_id = c.commande_id
WHERE c.commande_id = @cmd
ORDER BY p.sku;
GO

-- Q06 : produits jamais vendus (NOT EXISTS) ; total_jamais_vendus donne le nombre complet
SELECT TOP (20) p.produit_id, p.sku, p.designation, p.est_actif, p.stock_disponible,
       COUNT(*) OVER () AS total_jamais_vendus
FROM dbo.Produit AS p
WHERE NOT EXISTS (SELECT 1 FROM dbo.LigneCommande AS lc WHERE lc.produit_id = p.produit_id)
ORDER BY p.sku;
GO

/* ############################ BLOC 2 : Q07 à Q12 ############################ */

-- Q07 : produits actifs sous leur seuil d'alerte (RG-21), du plus gros manque au plus petit
SELECT TOP (20) produit_id, sku, designation, categorie_libelle,
       stock_disponible, seuil_alerte, manque,
       COUNT(*) OVER () AS total_en_alerte
FROM api.v_stock_alerte
ORDER BY manque DESC, sku;
GO

-- Q08 : clients sans commande depuis plus de 6 mois (ayant déjà commandé)
SELECT TOP (20) c.client_id, c.email, c.statut_compte,
       MAX(o.date_commande) AS derniere_commande,
       COUNT(*) AS nb_commandes,
       COUNT(*) OVER () AS total_clients_inactifs
FROM dbo.Client   AS c
JOIN dbo.Commande AS o ON o.client_id = c.client_id
GROUP BY c.client_id, c.email, c.statut_compte
HAVING MAX(o.date_commande) < DATEADD(MONTH, -6, SYSUTCDATETIME())
ORDER BY derniere_commande DESC, c.client_id;
GO

-- Q09 : clients n'ayant jamais commandé
SELECT COUNT(*) AS clients_jamais_commande,
       SUM(CASE WHEN c.statut_compte = 'Actif' THEN 1 ELSE 0 END) AS dont_comptes_actifs
FROM dbo.Client AS c
WHERE NOT EXISTS (SELECT 1 FROM dbo.Commande AS o WHERE o.client_id = c.client_id);
GO

-- Q10 : panier moyen TTC par client (commandes non annulées ; clients d'au moins 5 commandes)
WITH panier AS (
    SELECT o.client_id, o.commande_id, SUM(lc.montant_ttc) AS total_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    WHERE o.statut_commande <> 'Annulee'
    GROUP BY o.client_id, o.commande_id
)
SELECT TOP (20) p.client_id, c.email,
       COUNT(*) AS nb_commandes,
       CONVERT(DECIMAL(12,2), AVG(p.total_ttc)) AS panier_moyen_ttc,
       SUM(p.total_ttc) AS ca_ttc
FROM panier AS p
JOIN dbo.Client AS c ON c.client_id = p.client_id
GROUP BY p.client_id, c.email
HAVING COUNT(*) >= 5
ORDER BY panier_moyen_ttc DESC, p.client_id;
GO

-- Q11 : délai moyen, minimal et maximal entre commande et réception, par transporteur (vue api)
SELECT transporteur, nb_colis_recus, delai_moyen_jours, delai_min_jours, delai_max_jours
FROM api.v_delai_livraison_transporteur
ORDER BY delai_moyen_jours;
GO

-- Q12 : chiffre d'affaires mensuel (vente à la date de commande, commandes non annulées)
SELECT DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1) AS mois,
       COUNT(DISTINCT o.commande_id) AS nb_commandes,
       SUM(lc.montant_ht)  AS ca_ht,
       SUM(lc.montant_ttc) AS ca_ttc
FROM dbo.Commande      AS o
JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
WHERE o.statut_commande <> 'Annulee'
GROUP BY DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1)
ORDER BY mois;
GO

/* ############################ BLOC 3 : Q13 à Q17 ############################ */

-- Q13 : trésorerie mensuelle à la date de règlement (paiements validés uniquement)
SELECT DATEFROMPARTS(YEAR(date_reglement), MONTH(date_reglement), 1) AS mois,
       SUM(CASE WHEN type_operation = 'Encaissement'  THEN montant ELSE 0 END) AS encaisse,
       SUM(CASE WHEN type_operation = 'Remboursement' THEN montant ELSE 0 END) AS rembourse,
       SUM(CASE WHEN type_operation = 'Encaissement'  THEN montant ELSE -montant END) AS flux_net
FROM dbo.Paiement
WHERE statut_paiement = 'Valide' AND date_reglement IS NOT NULL
GROUP BY DATEFROMPARTS(YEAR(date_reglement), MONTH(date_reglement), 1)
ORDER BY mois;
GO

-- Q14 : taux de refus des encaissements par prestataire de paiement
SELECT fournisseur_psp,
       COUNT(*) AS nb_tentatives,
       SUM(CASE WHEN statut_paiement = 'Refuse' THEN 1 ELSE 0 END) AS nb_refus,
       CONVERT(DECIMAL(5,2), 100.0 * SUM(CASE WHEN statut_paiement = 'Refuse' THEN 1 ELSE 0 END) / COUNT(*)) AS taux_refus_pct
FROM dbo.Paiement
WHERE type_operation = 'Encaissement'
GROUP BY fournisseur_psp
ORDER BY taux_refus_pct DESC, fournisseur_psp;
GO

-- Q15 : nombre de colis par commande expédiée (RG-10 : une ou plusieurs livraisons)
SELECT t.nb_colis, COUNT(*) AS nb_commandes
FROM (SELECT commande_id, COUNT(*) AS nb_colis
      FROM dbo.Livraison
      GROUP BY commande_id) AS t
GROUP BY t.nb_colis
ORDER BY t.nb_colis;
GO

-- Q16 : remboursements à suivre après annulation d'une commande payée (RG-20)
SELECT COUNT(*) AS nb_commandes_a_rembourser,
       SUM(s.encaisse_net) AS montant_a_rendre,
       MIN(c.date_commande) AS plus_ancienne_commande
FROM dbo.Commande AS c
JOIN api.v_commande_solde AS s ON s.commande_id = c.commande_id
WHERE c.remboursement_requis = 1;
GO

-- Q17 : les 20 plus fortes variations de prix historisées (RG-11)
SELECT TOP (20) p.sku, p.designation, h.ancien_prix_ht, h.nouveau_prix_ht,
       CONVERT(DECIMAL(7,2), x.variation_pct) AS variation_pct, h.date_effet, h.auteur
FROM dbo.HistoriquePrixProduit AS h
JOIN dbo.Produit AS p ON p.produit_id = h.produit_id
CROSS APPLY (SELECT 100.0 * (h.nouveau_prix_ht - h.ancien_prix_ht) / NULLIF(h.ancien_prix_ht, 0) AS variation_pct) AS x
ORDER BY ABS(x.variation_pct) DESC, p.sku;
GO

/* ######################## BLOC 4 : Q18 à Q21 (avancées) ###################### */

-- Q18 [AVANCÉE 1 : CTE récursive] arborescence complète des catégories (niveau, chemin)
WITH arbre AS (
    SELECT c.categorie_id, c.code, c.libelle, 1 AS niveau,
           CONVERT(NVARCHAR(400), c.libelle) AS chemin
    FROM dbo.Categorie AS c
    WHERE c.parent_categorie_id IS NULL
    UNION ALL
    SELECT f.categorie_id, f.code, f.libelle, a.niveau + 1,
           CONVERT(NVARCHAR(400), CONCAT(a.chemin, N' > ', f.libelle))
    FROM dbo.Categorie AS f
    JOIN arbre AS a ON f.parent_categorie_id = a.categorie_id
)
SELECT REPLICATE(N'    ', a.niveau - 1) + a.libelle AS categorie,
       a.niveau, a.code, a.chemin,
       (SELECT COUNT(*) FROM dbo.Produit AS p WHERE p.categorie_id = a.categorie_id) AS nb_produits_directs
FROM arbre AS a
ORDER BY a.chemin
OPTION (MAXRECURSION 10);
GO

-- Q19 [AVANCÉE 2 : CTE récursive + part] CA TTC par catégorie racine, descendants inclus
WITH racine_de AS (
    SELECT c.categorie_id AS racine_id, c.categorie_id AS categorie_id
    FROM dbo.Categorie AS c
    WHERE c.parent_categorie_id IS NULL
    UNION ALL
    SELECT r.racine_id, f.categorie_id
    FROM racine_de AS r
    JOIN dbo.Categorie AS f ON f.parent_categorie_id = r.categorie_id
)
SELECT rc.libelle AS categorie_racine,
       COUNT(DISTINCT o.commande_id) AS nb_commandes,
       SUM(lc.quantite)    AS quantite_vendue,
       SUM(lc.montant_ttc) AS ca_ttc,
       CONVERT(DECIMAL(5,1), 100.0 * SUM(lc.montant_ttc) / SUM(SUM(lc.montant_ttc)) OVER ()) AS part_pct
FROM racine_de AS rd
JOIN dbo.Categorie     AS rc ON rc.categorie_id = rd.racine_id
JOIN dbo.Produit       AS p  ON p.categorie_id  = rd.categorie_id
JOIN dbo.LigneCommande AS lc ON lc.produit_id   = p.produit_id
JOIN dbo.Commande      AS o  ON o.commande_id   = lc.commande_id
WHERE o.statut_commande <> 'Annulee'
GROUP BY rc.libelle
ORDER BY ca_ttc DESC
OPTION (MAXRECURSION 10);
GO

-- Q20 [AVANCÉE 3 : comparaison de périodes, LAG] CA (vente) et encaissement net (trésorerie)
--      par mois, évolution du CA par rapport au mois précédent, écart vente / trésorerie
WITH ventes AS (
    SELECT DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1) AS mois,
           SUM(lc.montant_ttc) AS ca_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    WHERE o.statut_commande <> 'Annulee'
    GROUP BY DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1)
),
tresorerie AS (
    SELECT DATEFROMPARTS(YEAR(pa.date_reglement), MONTH(pa.date_reglement), 1) AS mois,
           SUM(CASE WHEN pa.type_operation = 'Encaissement' THEN pa.montant ELSE -pa.montant END) AS encaissement_net
    FROM dbo.Paiement AS pa
    WHERE pa.statut_paiement = 'Valide' AND pa.date_reglement IS NOT NULL
    GROUP BY DATEFROMPARTS(YEAR(pa.date_reglement), MONTH(pa.date_reglement), 1)
),
mensuel AS (
    SELECT COALESCE(v.mois, t.mois) AS mois,
           COALESCE(v.ca_ttc, 0)           AS ca_ttc,
           COALESCE(t.encaissement_net, 0) AS encaissement_net
    FROM ventes AS v
    FULL JOIN tresorerie AS t ON t.mois = v.mois
)
SELECT mois, ca_ttc,
       LAG(ca_ttc) OVER (ORDER BY mois) AS ca_mois_precedent,
       CONVERT(DECIMAL(7,2), 100.0 * (ca_ttc - LAG(ca_ttc) OVER (ORDER BY mois))
                                   / NULLIF(LAG(ca_ttc) OVER (ORDER BY mois), 0)) AS evolution_pct,
       encaissement_net,
       ca_ttc - encaissement_net AS ecart_vente_tresorerie
FROM mensuel
ORDER BY mois;
GO

-- Q21 [AVANCÉE 4 : LAG par catégorie + RANK] évolution du dernier mois complet par catégorie
WITH evo AS (
    SELECT v.mois, v.categorie_libelle, v.ca_ttc,
           LAG(v.ca_ttc) OVER (PARTITION BY v.categorie_id ORDER BY v.mois) AS ca_mois_precedent
    FROM api.v_ventes_mensuelles_categorie AS v
)
SELECT e.mois, e.categorie_libelle, e.ca_ttc, e.ca_mois_precedent,
       CONVERT(DECIMAL(7,2), 100.0 * (e.ca_ttc - e.ca_mois_precedent) / NULLIF(e.ca_mois_precedent, 0)) AS evolution_pct,
       RANK() OVER (ORDER BY (e.ca_ttc - e.ca_mois_precedent) DESC) AS rang_progression
FROM evo AS e
WHERE e.mois = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(SYSUTCDATETIME()), MONTH(SYSUTCDATETIME()), 1))
ORDER BY rang_progression, e.categorie_libelle;
GO

/* ######################## BLOC 5 : Q22 à Q25 (avancées) ###################### */

-- Q22 [AVANCÉE 5 : classement RANK] 10 produits les plus vendus du dernier trimestre civil complet
DECLARE @debut DATE = DATEADD(QUARTER, -1, DATEFROMPARTS(YEAR(SYSUTCDATETIME()), (DATEPART(QUARTER, SYSUTCDATETIME()) - 1) * 3 + 1, 1));
DECLARE @fin   DATE = DATEADD(QUARTER, 1, @debut);
WITH ventes AS (
    SELECT p.produit_id, p.sku, p.designation,
           SUM(lc.quantite)    AS quantite_vendue,
           SUM(lc.montant_ttc) AS ca_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    JOIN dbo.Produit       AS p  ON p.produit_id   = lc.produit_id
    WHERE o.statut_commande <> 'Annulee'
      AND o.date_commande >= @debut AND o.date_commande < @fin
    GROUP BY p.produit_id, p.sku, p.designation
),
classe AS (
    SELECT v.sku, v.designation, v.quantite_vendue, v.ca_ttc,
           RANK() OVER (ORDER BY v.quantite_vendue DESC) AS rang
    FROM ventes AS v
)
SELECT @debut AS trimestre_debut, cl.rang, cl.sku, cl.designation, cl.quantite_vendue, cl.ca_ttc
FROM classe AS cl
WHERE cl.rang <= 10
ORDER BY cl.rang, cl.sku;
GO

-- Q23 [AVANCÉE 6 : ROW_NUMBER + part cumulée] classement des clients par CA et part cumulée
WITH ca AS (
    SELECT o.client_id, SUM(lc.montant_ttc) AS ca_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    WHERE o.statut_commande <> 'Annulee'
    GROUP BY o.client_id
),
classe AS (
    SELECT client_id, ca_ttc,
           ROW_NUMBER() OVER (ORDER BY ca_ttc DESC, client_id) AS rang,
           SUM(ca_ttc) OVER (ORDER BY ca_ttc DESC, client_id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ca_cumule,
           SUM(ca_ttc) OVER () AS ca_total
    FROM ca
)
SELECT TOP (20) cl.rang, c.email, cl.ca_ttc,
       CONVERT(DECIMAL(5,2), 100.0 * cl.ca_ttc    / cl.ca_total) AS part_pct,
       CONVERT(DECIMAL(5,2), 100.0 * cl.ca_cumule / cl.ca_total) AS part_cumulee_pct
FROM classe AS cl
JOIN dbo.Client AS c ON c.client_id = cl.client_id
ORDER BY cl.rang;
GO

-- Q24 [AVANCÉE 7 : concentration, Pareto] combien de clients réalisent 80 % du CA ?
WITH ca AS (
    SELECT o.client_id, SUM(lc.montant_ttc) AS ca_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    WHERE o.statut_commande <> 'Annulee'
    GROUP BY o.client_id
),
classe AS (
    SELECT client_id, ca_ttc,
           SUM(ca_ttc) OVER (ORDER BY ca_ttc DESC, client_id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ca_cumule,
           SUM(ca_ttc) OVER () AS ca_total
    FROM ca
)
SELECT COUNT(*) AS nb_clients_pour_80pct_ca,
       (SELECT COUNT(*) FROM ca) AS nb_clients_acheteurs,
       CONVERT(DECIMAL(5,2), 100.0 * COUNT(*) / (SELECT COUNT(*) FROM ca)) AS pct_des_clients_acheteurs
FROM classe
WHERE (ca_cumule - ca_ttc) < 0.80 * ca_total;
GO

-- Q25 [AVANCÉE 8 : cumul annuel + moyenne mobile] CA mensuel, panier moyen, cumul de l'année,
--      moyenne mobile du CA sur 3 mois
WITH mensuel AS (
    SELECT DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1) AS mois,
           COUNT(DISTINCT o.commande_id) AS nb_commandes,
           SUM(lc.montant_ttc) AS ca_ttc
    FROM dbo.Commande      AS o
    JOIN dbo.LigneCommande AS lc ON lc.commande_id = o.commande_id
    WHERE o.statut_commande <> 'Annulee'
    GROUP BY DATEFROMPARTS(YEAR(o.date_commande), MONTH(o.date_commande), 1)
)
SELECT m.mois, m.nb_commandes, m.ca_ttc,
       CONVERT(DECIMAL(12,2), m.ca_ttc / m.nb_commandes) AS panier_moyen_ttc,
       SUM(m.ca_ttc) OVER (PARTITION BY YEAR(m.mois) ORDER BY m.mois ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ca_cumule_annee,
       CONVERT(DECIMAL(12,2), AVG(m.ca_ttc) OVER (ORDER BY m.mois ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)) AS ca_moyenne_mobile_3m
FROM mensuel AS m
ORDER BY m.mois;
GO
