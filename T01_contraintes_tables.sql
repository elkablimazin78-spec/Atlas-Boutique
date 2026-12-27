/* ============================================================================
   T01_contraintes_tables.sql : tests de refus et de succès sur les contraintes
   Prérequis : 02_tables.sql exécuté (fonctionne aussi avec le jeu de données chargé : les valeurs de test sont préfixées T01-).
   Principe : chaque test tente une opération ; on attend soit un refus (numéro
   d'erreur de contrainte), soit un succès. Tout est exécuté dans une transaction
   annulée à la fin : la base n'est pas modifiée. Les résultats sont gardés dans une variable de type table, qui n'est PAS annulée par le ROLLBACK (une table temporaire #R perdrait ses lignes). Résultat final : un tableau OK / ÉCHEC.
   Règles couvertes : RG-01, RG-02, RG-03, RG-04, RG-05, RG-06, RG-07, RG-08,
   RG-10, RG-13, RG-14, RG-18, RG-27, RG-28, RG-29.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;

DECLARE @R TABLE (id INT IDENTITY(1,1), regle VARCHAR(40), test NVARCHAR(120), attendu VARCHAR(30), obtenu VARCHAR(60), verdict VARCHAR(6));

DECLARE @n INT, @c1 INT, @c2 INT, @a1 INT, @a2 INT, @cat INT, @p INT, @cmd BIGINT;

BEGIN TRAN;

-- ---------------------------------------------------------------- données de base
INSERT dbo.Client (email, nom, prenom) VALUES (N'amine.alaoui@example.ma', N'Alaoui', N'Amine');
SET @c1 = SCOPE_IDENTITY();
INSERT dbo.Client (email, nom, prenom) VALUES (N'salma.benani@example.ma', N'Benani', N'Salma');
SET @c2 = SCOPE_IDENTITY();

INSERT dbo.Adresse (client_id, ligne1, code_postal, ville, pays, est_defaut) VALUES (@c1, N'12 rue Hassan II', '10000', N'Rabat', N'Maroc', 1);
SET @a1 = SCOPE_IDENTITY();
INSERT dbo.Adresse (client_id, ligne1, code_postal, ville, pays, est_defaut) VALUES (@c2, N'5 avenue Mohammed V', '20000', N'Casablanca', N'Maroc', 1);
SET @a2 = SCOPE_IDENTITY();

INSERT dbo.Categorie (code, libelle) VALUES ('T01-BUREAU', N'Articles de bureau');
SET @cat = SCOPE_IDENTITY();

INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
VALUES (@cat, 'CARNET-A5', N'Carnet A5', 10.03, 20.00, 100, 10);
SET @p = SCOPE_IDENTITY();

-- ---------------------------------------------------------------- RG-01 client
SET @n = 0;
BEGIN TRY INSERT dbo.Client (email, nom, prenom) VALUES (N'AMINE.ALAOUI@EXAMPLE.MA', N'Doublon', N'Casse'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-01', N'email en doublon (casse différente)', 'refus 2627', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 2627, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Client (email, nom, prenom) VALUES (N'pas-un-email', N'X', N'Y'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-01', N'email au format invalide', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Client (email, nom, prenom, statut_compte) VALUES (N'banni@example.ma', N'X', N'Y', 'Banni'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-22', N'statut de compte hors domaine', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-02 adresses
SET @n = 0;
BEGIN TRY INSERT dbo.Adresse (client_id, ligne1, code_postal, ville, pays) VALUES (@c1, N'8 rue des Orangers', '10000', N'Rabat', N'Maroc'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-02', N'2e adresse pour un même client', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Adresse (client_id, ligne1, code_postal, ville, pays, est_defaut) VALUES (@c1, N'9 rue Agdal', '10000', N'Rabat', N'Maroc', 1); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-02', N'2e adresse par défaut pour un client', 'refus 2601', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n IN (2601, 2627), 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-03 catégories
SET @n = 0;
BEGIN TRY UPDATE dbo.Categorie SET parent_categorie_id = categorie_id WHERE categorie_id = @cat; END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-03', N'catégorie parent d''elle-même', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-04 / RG-14 produits
SET @n = 0;
BEGIN TRY INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel) VALUES (@cat, 'CARNET-A5', N'Doublon SKU', 5, 20); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-04', N'SKU en doublon', 'refus 2627', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 2627, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel) VALUES (@cat, 'NEG-PRIX', N'Prix négatif', -1, 20); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-14', N'prix HT négatif', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel) VALUES (@cat, 'TVA-150', N'TVA absurde', 5, 150); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-14', N'taux de TVA à 150 %', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY UPDATE dbo.Produit SET stock_disponible = -1 WHERE produit_id = @p; END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-06', N'stock négatif', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-13 commande et FK composites
SET @n = 0;   -- adresse de livraison appartenant à un AUTRE client
BEGIN TRY
    INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande,
        snap_liv_ligne1, snap_liv_code_postal, snap_liv_ville, snap_liv_pays,
        snap_fact_ligne1, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
    VALUES (@c1, @a2, @a1, 'CMD-T-001', N'5 avenue Mohammed V', '20000', N'Casablanca', N'Maroc', N'12 rue Hassan II', '10000', N'Rabat', N'Maroc');
END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-13', N'livraison à l''adresse d''un autre client', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;   -- commande valide
BEGIN TRY
    INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande,
        snap_liv_ligne1, snap_liv_code_postal, snap_liv_ville, snap_liv_pays,
        snap_fact_ligne1, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
    VALUES (@c1, @a1, @a1, 'CMD-T-002', N'12 rue Hassan II', '10000', N'Rabat', N'Maroc', N'12 rue Hassan II', '10000', N'Rabat', N'Maroc');
    SET @cmd = SCOPE_IDENTITY();
END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-13', N'commande avec adresses du bon client', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY UPDATE dbo.Commande SET statut_commande = 'Perdue' WHERE commande_id = @cmd; END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-07', N'statut de commande hors domaine', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-05 / RG-14 lignes et scénario témoin
SET @n = 0;
BEGIN TRY INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva) VALUES (@cmd, @p, 0, 10.03, 20.00); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-14', N'quantité commandée égale à 0', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva) VALUES (@cmd, @p, 3, 10.03, 20.00);
INSERT @R
SELECT 'RG-14', N'scénario témoin : 3 × 10,03 HT à 20 % = 36,11 TTC', 'HT 30.09 / TTC 36.11',
       CONCAT('HT ', montant_ht, ' / TTC ', montant_ttc),
       IIF(montant_ht = 30.09 AND montant_ttc = 36.11, 'OK', 'ÉCHEC')
FROM dbo.LigneCommande WHERE commande_id = @cmd AND produit_id = @p;

SET @n = 0;
BEGIN TRY INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva) VALUES (@cmd, @p, 1, 10.03, 20.00); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-05', N'même produit deux fois dans une commande', 'refus 2627', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 2627, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-07 historique des statuts
SET @n = 0;
BEGIN TRY INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut) VALUES (@cmd, NULL, 'Payee'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-07', N'historique sans ancien statut hors création', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut) VALUES (@cmd, NULL, 'EnAttente'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-07', N'historique de création (ancien statut NULL)', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-08 / RG-18 paiements
SET @n = 0;
BEGIN TRY INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant) VALUES (@cmd, 'Encaissement', 'Valide', 'PSP_TEST', N'TX-0001', 0); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-14', N'paiement de montant 0', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant) VALUES (@cmd, 'Encaissement', 'Refuse', 'PSP_TEST', N'TX-0001', 10.00); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-08', N'paiement refusé enregistré', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant) VALUES (@cmd, 'Encaissement', 'Valide', 'PSP_TEST', N'TX-0001', 10.00); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-18', N'même référence PSP réutilisée', 'refus 2627', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 2627, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-10 / RG-28 / RG-29 livraisons
SET @n = 0;
BEGIN TRY INSERT dbo.Livraison (commande_id, transporteur, numero_suivi, statut_livraison, date_reception) VALUES (@cmd, 'AMANA', 'T01-SUIVI-001', 'Recue', NULL); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-28', N'colis "Recue" sans date de réception', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY
    INSERT dbo.Livraison (commande_id, transporteur, numero_suivi) VALUES (@cmd, 'AMANA', 'T01-SUIVI-001');
    INSERT dbo.Livraison (commande_id, transporteur, numero_suivi) VALUES (@cmd, 'AMANA', 'T01-SUIVI-002');
END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-10', N'2 livraisons distinctes pour une commande', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.Livraison (commande_id, transporteur, numero_suivi) VALUES (@cmd, 'AMANA', 'T01-SUIVI-001'); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-29', N'numéro de suivi en doublon chez un transporteur', 'refus 2627', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 2627, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- RG-06 / RG-27 mouvements de stock
SET @n = 0;
BEGIN TRY INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite) VALUES (@p, @cmd, 'Reservation', 3); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-06', N'réservation avec delta positif', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.MouvementStock (produit_id, type_mouvement, delta_quantite) VALUES (@p, 'Reappro', 0); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-27', N'réapprovisionnement nul', 'refus 547', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 547, 'OK', 'ÉCHEC'));

SET @n = 0;
BEGIN TRY INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite) VALUES (@p, @cmd, 'Reservation', -3); END TRY
BEGIN CATCH SET @n = ERROR_NUMBER(); END CATCH;
INSERT @R VALUES ('RG-06', N'réservation valide (delta négatif)', 'succès', IIF(@n = 0, 'accepté', CONCAT('erreur ', @n)), IIF(@n = 0, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- résultat
ROLLBACK TRAN;   -- la base reste vide

SELECT id, regle, test, attendu, obtenu, verdict FROM @R ORDER BY id;
SELECT COUNT(*) AS nb_tests,
       SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok,
       SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs
FROM @R;
GO
