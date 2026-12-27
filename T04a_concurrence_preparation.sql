/* ============================================================================
   T04a_concurrence_preparation.sql : test de concurrence RG-06, FENÊTRE 0 (préparation)
   Le test prouve la protection du DERNIER article avec DEUX sessions réelles (pas une simulation
   séquentielle) : le second acheteur doit subir une attente mesurée, puis un refus.

   Scénario : CONC-A a un stock de 1 (le dernier article) ; CONC-B a un stock de 10.
     Session A (T04b) réserve CONC-A et garde sa transaction ouverte 20 secondes.
     Session B (T04c) commande 2 CONC-B + 1 CONC-A : elle attend la fin de A, puis est refusée ;
     le refus doit aussi annuler la réservation des 2 CONC-B (panier indivisible).
   Ordre : T04a (cette fenêtre) -> T04b (fenêtre 1) puis, dans les 10 secondes, T04c (fenêtre 2)
           -> T04d (vérification et nettoyage).
   Ce script est rejouable : il supprime d'abord les données CONC-* d'un essai précédent.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO

-- nettoyage d'un éventuel essai précédent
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

-- produits de test, approvisionnés par la procédure (le stock reste égal à la somme des mouvements)
DECLARE @cat INT, @pa INT, @pb INT, @s INT;
SELECT TOP (1) @cat = categorie_id FROM dbo.Categorie ORDER BY categorie_id;
INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
VALUES (@cat, 'CONC-A', N'Dernier article (test de concurrence)', 10.03, 20.00, 0, 0);
SET @pa = SCOPE_IDENTITY();
INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
VALUES (@cat, 'CONC-B', N'Article abondant (test de concurrence)', 5.00, 20.00, 0, 0);
SET @pb = SCOPE_IDENTITY();
EXEC api.usp_reapprovisionner @pa, 1,  @s OUTPUT;
EXEC api.usp_reapprovisionner @pb, 10, @s OUTPUT;

SELECT sku, stock_disponible FROM dbo.Produit WHERE sku LIKE 'CONC-%' ORDER BY sku;   -- attendu : CONC-A = 1, CONC-B = 10
GO
