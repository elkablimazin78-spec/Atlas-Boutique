/* ============================================================================
   T05_securite.sql : tests de sécurité sous l'identité de chaque rôle (étape 10)
   Prérequis : 08_securite.sql exécuté (rôles, utilisateurs u_*, droits, DENY, masquage).
   Chaque test s'exécute dans sa propre transaction annulée, sous EXECUTE AS USER : la base n'est pas modifiée.
   Les préparations (@pre, @avant) tournent sous dbo avant le changement d'identité ; @sql tourne sous
   l'identité testée ; @apres (vérifications) tourne de nouveau sous dbo.
   Issues attendues : 'succes', 229 (permission refusée sur l'objet) ou 230 (permission refusée sur la colonne).
   Niveaux de préparation : 0 rien | 1 produit seul (stock 5) | 2 commande EnAttente de 3 unités (36,11 TTC) |
   4 + paiement complet + Payee. Variables : @pid @cmd @c @a @reste @l1 @deja @pay @clot @stock @k @st.
   Aides créées puis supprimées : dbo.usp_tst_preparer, dbo.usp_tst_securite.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_tst_preparer
    @pid INT OUTPUT, @cmd BIGINT OUTPUT, @c INT OUTPUT, @a INT OUTPUT,
    @stock INT = 5, @qte INT = 3
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @cat INT, @sku VARCHAR(40);
    DECLARE @panier api.type_ligne_panier;

    SELECT TOP (1) @c = cl.client_id, @a = ad.adresse_id
    FROM dbo.Client AS cl JOIN dbo.Adresse AS ad ON ad.client_id = cl.client_id
    WHERE cl.statut_compte = 'Actif'
    ORDER BY ad.adresse_id;
    SELECT TOP (1) @cat = categorie_id FROM dbo.Categorie ORDER BY categorie_id;

    SET @sku = CONCAT('TST-', REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''));
    INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
    VALUES (@cat, @sku, N'Produit de test', 10.03, 20.00, @stock, 1);
    SET @pid = SCOPE_IDENTITY();

    IF @qte > 0
    BEGIN
        INSERT @panier (produit_id, quantite) VALUES (@pid, @qte);
        EXEC api.usp_creer_commande @c, @a, @a, @panier, @cmd OUTPUT;
    END;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_tst_securite
    @regle VARCHAR(20), @utilisateur SYSNAME, @test NVARCHAR(200), @niveau INT,
    @avant NVARCHAR(MAX), @sql NVARCHAR(MAX), @apres NVARCHAR(MAX), @attendu VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @pre NVARCHAR(MAX) = N'', @batch NVARCHAR(MAX), @obtenu VARCHAR(20), @detail NVARCHAR(300);

    IF @niveau >= 1
        SET @pre = N'DECLARE @pid INT, @cmd BIGINT, @c INT, @a INT, @reste DECIMAL(12,2), @l1 BIGINT, @deja BIT, @pay BIGINT, @clot BIT, @stock INT, @k INT, @st VARCHAR(12); '
                 + CASE WHEN @niveau = 1
                        THEN N'EXEC dbo.usp_tst_preparer @pid OUTPUT, @cmd OUTPUT, @c OUTPUT, @a OUTPUT, 5, 0; '
                        ELSE N'EXEC dbo.usp_tst_preparer @pid OUTPUT, @cmd OUTPUT, @c OUTPUT, @a OUTPUT, 5, 3; ' END;
    IF @niveau >= 4
        SET @pre = @pre + N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-REF-1'', 36.11, ''Valide'', @reste OUTPUT; EXEC api.usp_changer_statut @cmd, ''Payee''; ';

    SET @batch = @pre + COALESCE(@avant, N'')
               + N' EXECUTE AS USER = N''' + @utilisateur + N'''; '
               + @sql
               + N' ; REVERT; '
               + COALESCE(@apres, N'');

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC sys.sp_executesql @batch;
        SET @obtenu = 'succes';
    END TRY
    BEGIN CATCH
        IF USER_NAME() <> N'dbo' REVERT;
        SET @obtenu = CONVERT(VARCHAR(20), ERROR_NUMBER());
        SET @detail = LEFT(ERROR_MESSAGE(), 300);
    END CATCH;

    IF USER_NAME() <> N'dbo' REVERT;
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    EXEC sys.sp_set_session_context @key = N'auteur', @value = NULL;
    EXEC sys.sp_set_session_context @key = N'motif',  @value = NULL;

    INSERT #recette (regle, utilisateur, test, attendu, obtenu, verdict, detail)
    VALUES (@regle, @utilisateur, @test, @attendu, @obtenu, IIF(@obtenu = @attendu, 'OK', 'ÉCHEC'), @detail);
END;
GO

-- ------------------------------------------------------------ Exécution des tests
DROP TABLE IF EXISTS #recette;
CREATE TABLE #recette (id INT IDENTITY(1,1), regle VARCHAR(20), utilisateur SYSNAME, test NVARCHAR(200),
                       attendu VARCHAR(20), obtenu VARCHAR(20), verdict VARCHAR(6), detail NVARCHAR(300));

-- Site web : aucun droit direct sur les tables, accès par vue et procédures (H-04)
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'aucun droit direct de lecture sur Commande', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Commande;', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'aucun droit direct de lecture sur Client', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Client;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-06', 'u_site_web', N'le site ne peut pas modifier le stock directement', 1, NULL,
    N'UPDATE dbo.Produit SET stock_disponible = 999 WHERE produit_id = @pid;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-04', 'u_site_web', N'le site ne peut pas supprimer un produit', 1, NULL,
    N'DELETE FROM dbo.Produit WHERE produit_id = @pid;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-25', 'u_site_web', N'le site ne peut pas fabriquer d''historique de statut', 2, NULL,
    N'INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut) VALUES (@cmd, ''EnAttente'', ''Payee'');', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'le site lit le catalogue actif par la vue', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM api.v_catalogue_actif;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'le site crée une commande par la procédure (chaînage de propriété)', 1, NULL,
    N'DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 2); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT; IF @n IS NULL THROW 59999, N''commande non créée'', 1;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'le site ne peut pas réapprovisionner', 1, NULL,
    N'EXEC api.usp_reapprovisionner @pid, 5;', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_site_web', N'le site ne lit pas la vue du stock en alerte', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM api.v_stock_alerte;', NULL, '229';

-- Gestionnaire du catalogue : droits par colonnes
EXEC dbo.usp_tst_securite 'RG-11', 'u_catalogue', N'le catalogue change un prix : accepté et historisé sans droit sur l''historique', 1, NULL,
    N'UPDATE dbo.Produit SET prix_ht_actuel = 12.00 WHERE produit_id = @pid;',
    N'IF NOT EXISTS (SELECT 1 FROM dbo.HistoriquePrixProduit WHERE produit_id = @pid AND nouveau_prix_ht = 12.00) THROW 59999, N''historique absent'', 1;', 'succes';
EXEC dbo.usp_tst_securite 'RG-06', 'u_catalogue', N'le catalogue ne peut pas modifier le stock (colonne non accordée)', 1, NULL,
    N'UPDATE dbo.Produit SET stock_disponible = 999 WHERE produit_id = @pid;', NULL, '230';
EXEC dbo.usp_tst_securite 'RG-04', 'u_catalogue', N'le catalogue ne peut pas supprimer un produit', 1, NULL,
    N'DELETE FROM dbo.Produit WHERE produit_id = @pid;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-04', 'u_catalogue', N'DENY DELETE l''emporte sur un GRANT DELETE (produit)', 1,
    N'GRANT DELETE ON dbo.Produit TO r_catalogue;',
    N'DELETE FROM dbo.Produit WHERE produit_id = @pid;', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_catalogue', N'le catalogue ne lit pas les paiements', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Paiement;', NULL, '229';

-- Logistique
EXEC dbo.usp_tst_securite 'RG-27', 'u_logistique', N'la logistique réapprovisionne par la procédure', 1, NULL,
    N'DECLARE @s INT; EXEC api.usp_reapprovisionner @pid, 5, @s OUTPUT;',
    N'IF (SELECT stock_disponible FROM dbo.Produit WHERE produit_id = @pid) <> 10 THROW 59999, N''stock incorrect'', 1;', 'succes';
EXEC dbo.usp_tst_securite 'RG-11', 'u_logistique', N'la logistique ne peut pas modifier un prix', 1, NULL,
    N'UPDATE dbo.Produit SET prix_ht_actuel = 1 WHERE produit_id = @pid;', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_logistique', N'la logistique ne peut pas rembourser', 2, NULL,
    N'EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB'', 1.00;', NULL, '229';

-- Service client
EXEC dbo.usp_tst_securite 'RG-12', 'u_service_client', N'le service client annule une commande par la procédure', 2, NULL,
    N'EXEC api.usp_annuler_commande @cmd;',
    N'IF (SELECT statut_commande FROM dbo.Commande WHERE commande_id = @cmd) <> ''Annulee'' THROW 59999, N''commande non annulée'', 1;', 'succes';
EXEC dbo.usp_tst_securite 'H-04', 'u_service_client', N'le service client consulte les commandes', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Commande;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'DDM', 'u_service_client', N'le service client voit l''e-mail en clair (UNMASK accordé)', 1, NULL,
    N'DECLARE @e NVARCHAR(254); SELECT @e = email FROM dbo.Client WHERE client_id = @c; IF @e LIKE N''%XXX@XXXX.com'' THROW 59999, N''e-mail masqué à tort'', 1;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'H-04', 'u_service_client', N'le service client ne peut pas modifier un client', 1, NULL,
    N'UPDATE dbo.Client SET nom = N''X'' WHERE client_id = @c;', NULL, '229';
EXEC dbo.usp_tst_securite 'H-04', 'u_service_client', N'le service client ne peut pas réapprovisionner', 1, NULL,
    N'EXEC api.usp_reapprovisionner @pid, 5;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-25', 'u_service_client', N'chaînage : il confirme un remboursement alors que UPDATE sur Paiement est refusé', 4,
    N'EXEC api.usp_annuler_commande @cmd; EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB-1'', 36.11, ''EnAttente'', @pay OUTPUT;',
    N'EXEC api.usp_confirmer_remboursement @pay;',
    N'IF (SELECT statut_paiement FROM dbo.Paiement WHERE paiement_id = @pay) <> ''Valide'' THROW 59999, N''remboursement non confirmé'', 1;', 'succes';
EXEC dbo.usp_tst_securite 'RG-25', 'u_service_client', N'le service client ne peut pas modifier un paiement directement', 4, NULL,
    N'UPDATE dbo.Paiement SET statut_paiement = ''Refuse'' WHERE commande_id = @cmd;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-25', 'u_service_client', N'DENY DELETE l''emporte sur un GRANT DELETE (historique des statuts)', 2,
    N'GRANT DELETE ON dbo.HistoriqueStatutCommande TO r_service_client;',
    N'DELETE FROM dbo.HistoriqueStatutCommande WHERE commande_id = @cmd;', NULL, '229';

-- Comptabilité
EXEC dbo.usp_tst_securite 'H-04', 'u_compta', N'la compta lit les paiements', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Paiement;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'DDM', 'u_compta', N'la compta ne lit pas la table Client', 1, NULL,
    N'DECLARE @e NVARCHAR(254); SELECT @e = email FROM dbo.Client WHERE client_id = @c;', NULL, '229';
EXEC dbo.usp_tst_securite 'DDM', 'u_compta', N'masquage : avec un droit de lecture mais sans UNMASK, l''e-mail est masqué', 1,
    N'GRANT SELECT ON dbo.Client TO r_compta;',
    N'DECLARE @e NVARCHAR(254); SELECT @e = email FROM dbo.Client WHERE client_id = @c; IF @e NOT LIKE N''%XXX@XXXX.com'' THROW 59999, N''e-mail non masqué'', 1;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'RG-25', 'u_compta', N'DENY UPDATE l''emporte sur un GRANT UPDATE (paiements)', 2,
    N'GRANT UPDATE ON dbo.Paiement TO r_compta;',
    N'UPDATE dbo.Paiement SET montant = 1 WHERE commande_id = @cmd;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-25', 'u_compta', N'DENY UPDATE l''emporte sur un GRANT UPDATE (mouvements de stock)', 2,
    N'GRANT UPDATE ON dbo.MouvementStock TO r_compta;',
    N'UPDATE dbo.MouvementStock SET delta_quantite = -1 WHERE commande_id = @cmd;', NULL, '229';
EXEC dbo.usp_tst_securite 'RG-25', 'u_catalogue', N'DENY UPDATE l''emporte sur un GRANT UPDATE (historique des prix)', 1,
    N'GRANT UPDATE ON dbo.HistoriquePrixProduit TO r_catalogue;',
    N'UPDATE dbo.HistoriquePrixProduit SET auteur = N''x'' WHERE produit_id = @pid;', NULL, '229';

-- Direction
EXEC dbo.usp_tst_securite 'H-04', 'u_direction', N'la direction lit les indicateurs par les vues', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM api.v_ventes_mensuelles_categorie;', NULL, 'succes';
EXEC dbo.usp_tst_securite 'H-04', 'u_direction', N'la direction n''a aucun droit direct sur Commande', 0, NULL,
    N'DECLARE @n BIGINT; SELECT @n = COUNT(*) FROM dbo.Commande;', NULL, '229';

-- ------------------------------------------------------------ Résultats
SELECT id, regle, utilisateur, test, attendu, obtenu, verdict, detail FROM #recette ORDER BY id;
SELECT COUNT(*) AS nb_tests, SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok, SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs FROM #recette;

-- les GRANT temporaires des tests ont bien été annulés : aucun GRANT UPDATE ou DELETE sur les historiques, attendu 0
SELECT COUNT(*) AS grants_residuels_sur_historiques
FROM sys.database_permissions AS p
WHERE p.class = 1 AND p.state IN ('G', 'W') AND p.permission_name IN ('UPDATE', 'DELETE')
  AND OBJECT_NAME(p.major_id) IN (N'HistoriquePrixProduit', N'HistoriqueStatutCommande', N'MouvementStock', N'Paiement');
GO

DROP TABLE IF EXISTS #recette;
DROP PROCEDURE IF EXISTS dbo.usp_tst_securite;
DROP PROCEDURE IF EXISTS dbo.usp_tst_preparer;
GO
