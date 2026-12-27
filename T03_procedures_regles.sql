/* ============================================================================
   T03_procedures_regles.sql : tests fonctionnels des procédures, triggers et règles (étape 8)
   Prérequis : scripts 05, 06, 06b, 07 exécutés (jeu de données 09 chargé).
   Principe : CHAQUE test s'exécute dans sa propre transaction, annulée à la fin ; la base n'est donc
   pas modifiée (vérifié à la fin par un comptage avant / après sur les 11 tables).
   Une transaction par test est indispensable : en cas de refus, une procédure ou un trigger annule
   la transaction entière (ROLLBACK puis THROW) ; plusieurs refus dans une même transaction se
   masqueraient les uns les autres.
   Verdict : OK si l'issue obtenue ('succes' ou numéro d'erreur) est celle attendue. Un test de succès
   vérifie ses résultats lui-même et lève l'erreur 59999 si une assertion échoue.
   Complète T01 (contraintes des tables), T02 (vues) et T04 (concurrence).
   Aides créées puis supprimées par ce script : dbo.usp_tst_preparer, dbo.usp_tst_executer.
   Niveaux de préparation : 0 rien | 1 produit seul (stock 5) | 2 commande EnAttente de 3 unités
   à 10,03 HT (36,11 TTC) | 3 + paiement complet validé | 4 + Payee | 5 + Preparee | 6 + colis + Expediee.
   Variables disponibles dans les tests : @pid @cmd @c @a @reste @l1 @deja @pay @clot @stock @k @st.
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

CREATE OR ALTER PROCEDURE dbo.usp_tst_executer
    @regle VARCHAR(20), @test NVARCHAR(200), @niveau INT, @sql NVARCHAR(MAX), @attendu VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @pre NVARCHAR(MAX) = N'', @obtenu VARCHAR(20), @detail NVARCHAR(300);

    IF @niveau >= 1
        SET @pre = N'DECLARE @pid INT, @cmd BIGINT, @c INT, @a INT, @reste DECIMAL(12,2), @l1 BIGINT, @deja BIT, @pay BIGINT, @clot BIT, @stock INT, @k INT, @st VARCHAR(12); '
                 + CASE WHEN @niveau = 1
                        THEN N'EXEC dbo.usp_tst_preparer @pid OUTPUT, @cmd OUTPUT, @c OUTPUT, @a OUTPUT, 5, 0; '
                        ELSE N'EXEC dbo.usp_tst_preparer @pid OUTPUT, @cmd OUTPUT, @c OUTPUT, @a OUTPUT, 5, 3; ' END;
    IF @niveau >= 3
        SET @pre = @pre + N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-REF-1'', 36.11, ''Valide'', @reste OUTPUT; ';
    IF @niveau >= 4
        SET @pre = @pre + N'EXEC api.usp_changer_statut @cmd, ''Payee''; ';
    IF @niveau >= 5
        SET @pre = @pre + N'EXEC api.usp_changer_statut @cmd, ''Preparee''; ';
    IF @niveau >= 6
        SET @pre = @pre + N'EXEC api.usp_enregistrer_livraison @cmd, ''AMANA'', ''T-SUIVI-1'', @l1 OUTPUT; EXEC api.usp_changer_statut @cmd, ''Expediee''; ';

    SET @sql = @pre + @sql;

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC sys.sp_executesql @sql;
        SET @obtenu = 'succes';
    END TRY
    BEGIN CATCH
        SET @obtenu = CONVERT(VARCHAR(20), ERROR_NUMBER());
        SET @detail = LEFT(ERROR_MESSAGE(), 300);
    END CATCH;

    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    EXEC sys.sp_set_session_context @key = N'auteur', @value = NULL;
    EXEC sys.sp_set_session_context @key = N'motif',  @value = NULL;

    INSERT #recette (regle, test, attendu, obtenu, verdict, detail)
    VALUES (@regle, @test, @attendu, @obtenu, IIF(@obtenu = @attendu, 'OK', 'ÉCHEC'), @detail);
END;
GO

-- ------------------------------------------------------------ Exécution des tests
DROP TABLE IF EXISTS #recette;
CREATE TABLE #recette (id INT IDENTITY(1,1), regle VARCHAR(20), test NVARCHAR(200), attendu VARCHAR(20),
                       obtenu VARCHAR(20), verdict VARCHAR(6), detail NVARCHAR(300));

DECLARE @avant BIGINT = (SELECT COUNT_BIG(*) FROM dbo.Client) + (SELECT COUNT_BIG(*) FROM dbo.Adresse)
    + (SELECT COUNT_BIG(*) FROM dbo.Categorie) + (SELECT COUNT_BIG(*) FROM dbo.Produit)
    + (SELECT COUNT_BIG(*) FROM dbo.HistoriquePrixProduit) + (SELECT COUNT_BIG(*) FROM dbo.Commande)
    + (SELECT COUNT_BIG(*) FROM dbo.LigneCommande) + (SELECT COUNT_BIG(*) FROM dbo.HistoriqueStatutCommande)
    + (SELECT COUNT_BIG(*) FROM dbo.Paiement) + (SELECT COUNT_BIG(*) FROM dbo.Livraison)
    + (SELECT COUNT_BIG(*) FROM dbo.MouvementStock);

-- RG-05, RG-11, RG-24 : prix figé, historique des prix, auteur
EXEC dbo.usp_tst_executer 'RG-05', N'prix figé : modifier le prix du produit ne change pas la commande passée', 2,
    N'UPDATE dbo.Produit SET prix_ht_actuel = 99.00 WHERE produit_id = @pid; IF (SELECT prix_unitaire_ht FROM dbo.LigneCommande WHERE commande_id = @cmd) <> 10.03 THROW 59999, N''prix de la ligne modifié'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-11', N'UPDATE direct du prix : une ligne d''historique (ancien et nouveau prix)', 1,
    N'UPDATE dbo.Produit SET prix_ht_actuel = 12.50 WHERE produit_id = @pid; IF (SELECT COUNT(*) FROM dbo.HistoriquePrixProduit WHERE produit_id = @pid AND ancien_prix_ht = 10.03 AND nouveau_prix_ht = 12.50) <> 1 THROW 59999, N''historique absent'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-11', N'3 prix modifiés par une seule requête : 3 lignes d''historique (trigger ensembliste)', 0,
    N'EXEC sys.sp_set_session_context N''auteur'', N''tst_prix''; UPDATE dbo.Produit SET prix_ht_actuel = prix_ht_actuel + 1 WHERE produit_id IN (SELECT TOP (3) produit_id FROM dbo.Produit ORDER BY produit_id); IF (SELECT COUNT(*) FROM dbo.HistoriquePrixProduit WHERE auteur = N''tst_prix'') <> 3 THROW 59999, N''historique incomplet'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-24', N'auteur du contexte applicatif sur le prix (historique) ', 1,
    N'EXEC sys.sp_set_session_context N''auteur'', N''tst_user''; UPDATE dbo.Produit SET prix_ht_actuel = 11.00 WHERE produit_id = @pid; IF NOT EXISTS (SELECT 1 FROM dbo.HistoriquePrixProduit WHERE produit_id = @pid AND auteur = N''tst_user'') THROW 59999, N''auteur du prix non enregistré'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-24', N'auteur du contexte applicatif sur le stock et sur le statut (création de commande)', 1,
    N'EXEC sys.sp_set_session_context N''auteur'', N''tst_user''; DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 2); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT; IF NOT EXISTS (SELECT 1 FROM dbo.MouvementStock WHERE commande_id = @n AND auteur = N''tst_user'') OR NOT EXISTS (SELECT 1 FROM dbo.HistoriqueStatutCommande WHERE commande_id = @n AND auteur = N''tst_user'') THROW 59999, N''auteur non enregistré'', 1;', 'succes';

-- RG-06, RG-22 : stock et compte client
EXEC dbo.usp_tst_executer 'RG-06', N'stock insuffisant : 3 unités demandées pour un stock de 2', 1,
    N'UPDATE dbo.Produit SET stock_disponible = 2 WHERE produit_id = @pid; DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 3); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT;', '50042';
EXEC dbo.usp_tst_executer 'RG-06', N'produit retiré de la vente : non commandable', 1,
    N'UPDATE dbo.Produit SET est_actif = 0 WHERE produit_id = @pid; DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 1); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT;', '50042';
EXEC dbo.usp_tst_executer 'RG-22', N'client suspendu : nouvelle commande refusée', 1,
    N'UPDATE dbo.Client SET statut_compte = ''Suspendu'' WHERE client_id = @c; DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 1); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT;', '50041';
EXEC dbo.usp_tst_executer 'RG-22', N'client inactif : nouvelle commande refusée', 1,
    N'UPDATE dbo.Client SET statut_compte = ''Inactif'' WHERE client_id = @c; DECLARE @p api.type_ligne_panier, @n BIGINT; INSERT @p VALUES (@pid, 1); EXEC api.usp_creer_commande @c, @a, @a, @p, @n OUTPUT;', '50041';

-- RG-12, RG-20, RG-26 : annulation
EXEC dbo.usp_tst_executer 'RG-12', N'annulation d''une commande EnAttente : stock remis à 5', 2,
    N'EXEC api.usp_annuler_commande @cmd; IF (SELECT stock_disponible FROM dbo.Produit WHERE produit_id = @pid) <> 5 OR (SELECT statut_commande FROM dbo.Commande WHERE commande_id = @cmd) <> ''Annulee'' THROW 59999, N''stock ou statut incorrect'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-12', N'annulation d''une commande Payee : stock remis à 5', 4,
    N'EXEC api.usp_annuler_commande @cmd; IF (SELECT stock_disponible FROM dbo.Produit WHERE produit_id = @pid) <> 5 THROW 59999, N''stock non remis'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-12', N'annulation d''une commande Preparee : stock remis à 5', 5,
    N'EXEC api.usp_annuler_commande @cmd; IF (SELECT stock_disponible FROM dbo.Produit WHERE produit_id = @pid) <> 5 THROW 59999, N''stock non remis'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-20', N'commande payée annulée : remboursement à suivre, aucun remboursement créé automatiquement', 4,
    N'EXEC api.usp_annuler_commande @cmd; IF (SELECT remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd) <> 1 OR EXISTS (SELECT 1 FROM dbo.Paiement WHERE commande_id = @cmd AND type_operation = ''Remboursement'') THROW 59999, N''suivi de remboursement incorrect'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-20', N'commande non payée annulée : aucun remboursement à suivre', 2,
    N'EXEC api.usp_annuler_commande @cmd; IF (SELECT remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd) <> 0 THROW 59999, N''indicateur levé à tort'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-26', N'annulation rejouée : pas de seconde remise en stock', 4,
    N'EXEC api.usp_annuler_commande @cmd; EXEC api.usp_annuler_commande @cmd, NULL, @deja OUTPUT; IF @deja <> 1 OR (SELECT stock_disponible FROM dbo.Produit WHERE produit_id = @pid) <> 5 THROW 59999, N''double remise en stock'', 1;', 'succes';

-- RG-16 : graphe des statuts
EXEC dbo.usp_tst_executer 'RG-16', N'annulation d''une commande Expediee refusée par la procédure', 6,
    N'EXEC api.usp_annuler_commande @cmd;', '50071';
EXEC dbo.usp_tst_executer 'RG-16', N'Expediee vers Annulee par UPDATE direct : refusé par le trigger', 6,
    N'UPDATE dbo.Commande SET statut_commande = ''Annulee'' WHERE commande_id = @cmd;', '50031';
EXEC dbo.usp_tst_executer 'RG-16', N'Livree vers Payee par UPDATE direct : refusé par le trigger', 6,
    N'EXEC api.usp_confirmer_reception @l1, @clot OUTPUT; UPDATE dbo.Commande SET statut_commande = ''Payee'' WHERE commande_id = @cmd;', '50031';
EXEC dbo.usp_tst_executer 'RG-16', N'saut EnAttente vers Livree par UPDATE direct : refusé par le trigger', 2,
    N'UPDATE dbo.Commande SET statut_commande = ''Livree'' WHERE commande_id = @cmd;', '50031';
EXEC dbo.usp_tst_executer 'RG-16', N'EnAttente vers Preparee par la procédure : refusé', 2,
    N'EXEC api.usp_changer_statut @cmd, ''Preparee'';', '50061';
EXEC dbo.usp_tst_executer 'RG-16', N'usp_changer_statut refuse Annulee (il faut usp_annuler_commande)', 2,
    N'EXEC api.usp_changer_statut @cmd, ''Annulee'';', '50060';

-- RG-15, RG-08, RG-18 : paiements
EXEC dbo.usp_tst_executer 'RG-15', N'passage à Payee avec un paiement partiel : refusé', 2,
    N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-REF-P'', 10.00, ''Valide'', @reste OUTPUT; EXEC api.usp_changer_statut @cmd, ''Payee'';', '50063';
EXEC dbo.usp_tst_executer 'RG-15', N'encaissement supérieur au solde exigible : refusé', 2,
    N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-REF-X'', 40.00, ''Valide'', @reste OUTPUT;', '50052';
EXEC dbo.usp_tst_executer 'RG-15', N'passage à Payee avec règlement complet : accepté', 3,
    N'EXEC api.usp_changer_statut @cmd, ''Payee''; IF (SELECT statut_commande FROM dbo.Commande WHERE commande_id = @cmd) <> ''Payee'' THROW 59999, N''statut non modifié'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-08', N'scénario témoin : refus sans effet, puis 10,00 encaissés, reste 26,11 MAD', 2,
    N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-R1'', 36.11, ''Refuse'', @reste OUTPUT; IF @reste <> 36.11 THROW 59999, N''un refus a augmenté l''''encaissé'', 1; EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-R2'', 10.00, ''Valide'', @reste OUTPUT; IF @reste <> 26.11 THROW 59999, N''reste à payer incorrect'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-18', N'même référence de transaction chez un même prestataire : refusée', 3,
    N'EXEC api.usp_enregistrer_paiement @cmd, ''PSP_T'', N''T-REF-1'', 5.00, ''Refuse'', @reste OUTPUT;', '50053';

-- RG-17, RG-10, RG-28, RG-29 : livraisons
EXEC dbo.usp_tst_executer 'RG-17', N'expédition sans livraison associée : refusée', 5,
    N'EXEC api.usp_changer_statut @cmd, ''Expediee'';', '50064';
EXEC dbo.usp_tst_executer 'RG-17', N'livraison enregistrée pour une commande EnAttente : refusée', 2,
    N'EXEC api.usp_enregistrer_livraison @cmd, ''AMANA'', ''T-S-0'', @l1 OUTPUT;', '50100';
EXEC dbo.usp_tst_executer 'RG-10', N'2 colis : le premier reçu laisse Expediee, le dernier reçu clôt la commande', 6,
    N'DECLARE @l2 BIGINT; EXEC api.usp_enregistrer_livraison @cmd, ''AMANA'', ''T-SUIVI-2'', @l2 OUTPUT; EXEC api.usp_confirmer_reception @l1, @clot OUTPUT; IF @clot <> 0 OR (SELECT statut_commande FROM dbo.Commande WHERE commande_id = @cmd) <> ''Expediee'' THROW 59999, N''clôture prématurée'', 1; EXEC api.usp_confirmer_reception @l2, @clot OUTPUT; IF @clot <> 1 OR (SELECT statut_commande FROM dbo.Commande WHERE commande_id = @cmd) <> ''Livree'' THROW 59999, N''commande non clôturée'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-28', N'colis déjà reçu : seconde réception refusée', 6,
    N'EXEC api.usp_confirmer_reception @l1, @clot OUTPUT; EXEC api.usp_confirmer_reception @l1, @clot OUTPUT;', '50111';
EXEC dbo.usp_tst_executer 'RG-29', N'numéro de suivi en double chez un transporteur : refusé', 6,
    N'EXEC api.usp_enregistrer_livraison @cmd, ''AMANA'', ''T-SUIVI-1'', @l1 OUTPUT;', '50101';

-- RG-19, RG-20 : remboursements
EXEC dbo.usp_tst_executer 'RG-19', N'remboursement supérieur à l''encaissement net : refusé', 4,
    N'EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB-1'', 40.00, ''Valide'', @pay OUTPUT;', '50081';
EXEC dbo.usp_tst_executer 'RG-19', N'remboursements cumulés au-delà de l''encaissement : le second est refusé', 4,
    N'EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB-1'', 20.00, ''Valide'', @pay OUTPUT; EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB-2'', 20.00, ''Valide'', @pay OUTPUT;', '50081';
EXEC dbo.usp_tst_executer 'RG-20', N'remboursement déclenché puis confirmé : l''indicateur reste levé puis tombe à 0', 4,
    N'EXEC api.usp_annuler_commande @cmd; EXEC api.usp_enregistrer_remboursement @cmd, ''PSP_T'', N''T-RMB-1'', 36.11, ''EnAttente'', @pay OUTPUT; IF (SELECT remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd) <> 1 THROW 59999, N''indicateur levé trop tôt'', 1; EXEC api.usp_confirmer_remboursement @pay; IF (SELECT remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd) <> 0 THROW 59999, N''indicateur non retombé'', 1;', 'succes';

-- RG-27 : réapprovisionnement
EXEC dbo.usp_tst_executer 'RG-27', N'réapprovisionnement nul : refusé', 1,
    N'EXEC api.usp_reapprovisionner @pid, 0, @stock OUTPUT;', '50120';
EXEC dbo.usp_tst_executer 'RG-27', N'réapprovisionnement négatif : refusé', 1,
    N'EXEC api.usp_reapprovisionner @pid, -5, @stock OUTPUT;', '50120';
EXEC dbo.usp_tst_executer 'RG-27', N'réapprovisionnement de 10 : stock 15 et mouvement tracé', 1,
    N'EXEC api.usp_reapprovisionner @pid, 10, @stock OUTPUT; IF @stock <> 15 OR NOT EXISTS (SELECT 1 FROM dbo.MouvementStock WHERE produit_id = @pid AND type_mouvement = ''Reappro'' AND delta_quantite = 10) THROW 59999, N''stock ou mouvement incorrect'', 1;', 'succes';

-- RG-23 : arborescence sans cycle
EXEC dbo.usp_tst_executer 'RG-23', N'cycle direct : A sous B puis B sous A refusé', 0,
    N'DECLARE @a INT, @b INT; INSERT dbo.Categorie (code, libelle) VALUES (''TCY-A'', N''A''); SET @a = SCOPE_IDENTITY(); INSERT dbo.Categorie (code, libelle, parent_categorie_id) VALUES (''TCY-B'', N''B'', @a); SET @b = SCOPE_IDENTITY(); UPDATE dbo.Categorie SET parent_categorie_id = @b WHERE categorie_id = @a;', '50023';
EXEC dbo.usp_tst_executer 'RG-23', N'cycle indirect : A, B sous A, C sous B, puis A sous C refusé', 0,
    N'DECLARE @a INT, @b INT, @c INT; INSERT dbo.Categorie (code, libelle) VALUES (''TCY-A'', N''A''); SET @a = SCOPE_IDENTITY(); INSERT dbo.Categorie (code, libelle, parent_categorie_id) VALUES (''TCY-B'', N''B'', @a); SET @b = SCOPE_IDENTITY(); INSERT dbo.Categorie (code, libelle, parent_categorie_id) VALUES (''TCY-C'', N''C'', @b); SET @c = SCOPE_IDENTITY(); UPDATE dbo.Categorie SET parent_categorie_id = @c WHERE categorie_id = @a;', '50023';
EXEC dbo.usp_tst_executer 'RG-23', N'déplacement valide dans l''arborescence : accepté', 0,
    N'DECLARE @a INT, @b INT, @c INT; INSERT dbo.Categorie (code, libelle) VALUES (''TCY-A'', N''A''); SET @a = SCOPE_IDENTITY(); INSERT dbo.Categorie (code, libelle, parent_categorie_id) VALUES (''TCY-B'', N''B'', @a); SET @b = SCOPE_IDENTITY(); INSERT dbo.Categorie (code, libelle) VALUES (''TCY-C'', N''C''); SET @c = SCOPE_IDENTITY(); UPDATE dbo.Categorie SET parent_categorie_id = @b WHERE categorie_id = @c;', 'succes';

-- RG-13, RG-09, RG-07 : archive, carte bancaire, cycle de vie
EXEC dbo.usp_tst_executer 'RG-13', N'adresse figée : modifier l''adresse du client ne change pas la commande', 2,
    N'UPDATE dbo.Adresse SET ligne1 = N''Adresse modifiée après commande'' WHERE adresse_id = @a; IF (SELECT snap_liv_ligne1 FROM dbo.Commande WHERE commande_id = @cmd) = N''Adresse modifiée après commande'' THROW 59999, N''archive modifiée'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-09', N'aucune colonne de type numéro de carte dans Paiement', 0,
    N'IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N''dbo.Paiement'') AND (name LIKE ''%card%'' OR name LIKE ''%carte%'' OR name LIKE ''%cvv%'' OR name = ''pan'')) THROW 59999, N''colonne de carte détectée'', 1;', 'succes';
EXEC dbo.usp_tst_executer 'RG-07', N'cycle de vie complet : 5 lignes d''historique, 5 statuts atteints', 6,
    N'EXEC api.usp_confirmer_reception @l1, @clot OUTPUT; SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande WHERE commande_id = @cmd; IF @k <> 5 OR (SELECT COUNT(DISTINCT nouveau_statut) FROM dbo.HistoriqueStatutCommande WHERE commande_id = @cmd) <> 5 THROW 59999, N''historique incomplet'', 1;', 'succes';

-- ------------------------------------------------------------ Résultats
DECLARE @apres BIGINT = (SELECT COUNT_BIG(*) FROM dbo.Client) + (SELECT COUNT_BIG(*) FROM dbo.Adresse)
    + (SELECT COUNT_BIG(*) FROM dbo.Categorie) + (SELECT COUNT_BIG(*) FROM dbo.Produit)
    + (SELECT COUNT_BIG(*) FROM dbo.HistoriquePrixProduit) + (SELECT COUNT_BIG(*) FROM dbo.Commande)
    + (SELECT COUNT_BIG(*) FROM dbo.LigneCommande) + (SELECT COUNT_BIG(*) FROM dbo.HistoriqueStatutCommande)
    + (SELECT COUNT_BIG(*) FROM dbo.Paiement) + (SELECT COUNT_BIG(*) FROM dbo.Livraison)
    + (SELECT COUNT_BIG(*) FROM dbo.MouvementStock);

SELECT id, regle, test, attendu, obtenu, verdict, detail FROM #recette ORDER BY id;
SELECT COUNT(*) AS nb_tests, SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok, SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs FROM #recette;
SELECT @avant AS lignes_avant, @apres AS lignes_apres, IIF(@avant = @apres, 'OK : base inchangée', 'ÉCHEC : la base a changé') AS controle;
GO

DROP TABLE IF EXISTS #recette;
DROP PROCEDURE IF EXISTS dbo.usp_tst_executer;
DROP PROCEDURE IF EXISTS dbo.usp_tst_preparer;
GO
