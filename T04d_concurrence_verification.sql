/* ============================================================================
   T04d_concurrence_verification.sql : FENÊTRE 3 (vérification puis nettoyage)
   À lancer quand A et B ont terminé. Les 4 premières grilles sont les contrôles ;
   le nettoyage final supprime les données CONC-* (lancez-le après avoir photographié les grilles).
   ============================================================================ */
USE AtlasBoutique;
SET NOCOUNT ON;

-- 1) stocks finaux : attendu CONC-A = 0 (vendu une seule fois) et CONC-B = 10 (panier de B annulé en bloc)
SELECT sku, stock_disponible FROM dbo.Produit WHERE sku LIKE 'CONC-%' ORDER BY sku;

-- 2) une seule commande contient le dernier article : attendu 1
SELECT COUNT(DISTINCT lc.commande_id) AS commandes_contenant_conc_a
FROM dbo.LigneCommande AS lc JOIN dbo.Produit AS p ON p.produit_id = lc.produit_id WHERE p.sku = 'CONC-A';

-- 3) aucune commande ne contient CONC-B : attendu 0 (réservation indivisible)
SELECT COUNT(DISTINCT lc.commande_id) AS commandes_contenant_conc_b
FROM dbo.LigneCommande AS lc JOIN dbo.Produit AS p ON p.produit_id = lc.produit_id WHERE p.sku = 'CONC-B';

-- 4) invariant : stock disponible = somme des mouvements de stock (écart attendu : 0 pour les deux produits)
SELECT p.sku, p.stock_disponible, SUM(m.delta_quantite) AS somme_mouvements,
       p.stock_disponible - SUM(m.delta_quantite) AS ecart
FROM dbo.Produit AS p JOIN dbo.MouvementStock AS m ON m.produit_id = p.produit_id
WHERE p.sku LIKE 'CONC-%' GROUP BY p.sku, p.stock_disponible ORDER BY p.sku;
GO

-- ------------------------------------------------------------ nettoyage
DECLARE @pids TABLE (id INT PRIMARY KEY);
DECLARE @cmds TABLE (id BIGINT PRIMARY KEY);
INSERT @pids SELECT produit_id FROM dbo.Produit WHERE sku LIKE 'CONC-%';
INSERT @cmds SELECT DISTINCT commande_id FROM dbo.LigneCommande WHERE produit_id IN (SELECT id FROM @pids);
DELETE FROM dbo.MouvementStock WHERE produit_id IN (SELECT id FROM @pids) OR commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.HistoriqueStatutCommande WHERE commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.Paiement WHERE commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.Livraison WHERE commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.LigneCommande WHERE commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.Commande WHERE commande_id IN (SELECT id FROM @cmds);
DELETE FROM dbo.HistoriquePrixProduit WHERE produit_id IN (SELECT id FROM @pids);
DELETE FROM dbo.Produit WHERE produit_id IN (SELECT id FROM @pids);
SELECT COUNT(*) AS produits_conc_restants FROM dbo.Produit WHERE sku LIKE 'CONC-%';   -- attendu : 0
GO
