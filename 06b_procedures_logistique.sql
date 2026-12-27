/* ============================================================================
   06b_procedures_logistique.sql : 3 procédures de logistique du schéma api (étape 7c)
   Suite de 06_procedures.sql (à exécuter après lui). Rejouable : oui (CREATE OR ALTER).

     api.usp_enregistrer_livraison   RG-10, RG-17, RG-29  ajoute un colis (transporteur, suivi)
     api.usp_confirmer_reception     RG-10, RG-28         reçoit un colis ; le dernier clôt la commande
     api.usp_reapprovisionner        RG-24, RG-27         apport de stock strictement positif

   CHOIX DE CONCEPTION (justification / alternative écartée)
   1) Un colis s'enregistre tant que la commande est Preparee (premier colis, qui rend ensuite
      l'expédition possible : RG-17) ou Expediee (colis supplémentaire : RG-10). Le passage à
      Expediee reste une action explicite de usp_changer_statut. Alternative écartée :
      expédier automatiquement la commande au premier colis : le contrôle RG-17 deviendrait
      invérifiable (il ne pourrait plus échouer).
   2) La clôture de la commande est automatique : quand le dernier colis enregistré est reçu,
      la commande passe à Livree dans la même transaction (RG-10). Alternative écartée :
      laisser l'appelant demander Livree : oubli possible, commande bloquée à Expediee.
      Limite assumée : tous les colis d'une commande doivent être enregistrés avant la
      première réception.
   3) RG-28 est garanti par la clause WHERE statut_livraison = 'Expediee' de l'UPDATE et par la
      vérification du nombre de lignes modifiées : deux confirmations simultanées du même colis
      ne passent pas ensemble. Alternative écartée : lire le statut puis écrire (course possible).
   4) RG-27 : refus avant toute écriture si la quantité n'est pas strictement positive ; le
      CHECK CK_Mvt_delta de MouvementStock reste le filet de sécurité. Le solde et le mouvement
      sont écrits dans la même transaction (le solde reste égal à la somme des mouvements).
   Codes d'erreur : 50100 statut de commande incompatible avec une livraison, 50101 RG-29 suivi en
   double, 50102 commande inexistante, 50103 transporteur ou suivi manquant, 50110 livraison
   inexistante, 50111 RG-28 colis déjà reçu, 50112 commande non expédiée, 50120 RG-27 quantité
   non positive, 50121 produit inexistant.
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ------------------------------------------------------------------------------------------
   1) Enregistrement d'un colis
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_enregistrer_livraison
    @commande_id  BIGINT,
    @transporteur VARCHAR(60),
    @numero_suivi VARCHAR(60),
    @livraison_id BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @statut VARCHAR(12);
    SET @livraison_id = NULL;

    IF NULLIF(LTRIM(RTRIM(@transporteur)), '') IS NULL OR NULLIF(LTRIM(RTRIM(@numero_suivi)), '') IS NULL
        THROW 50103, N'RG-17 : le transporteur et le numéro de suivi sont obligatoires.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @statut = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @statut IS NULL THROW 50102, N'Commande inexistante.', 1;
        IF @statut NOT IN ('Preparee', 'Expediee')
            THROW 50100, N'Une livraison ne s''enregistre que pour une commande Preparee ou Expediee.', 1;

        INSERT dbo.Livraison (commande_id, transporteur, numero_suivi, auteur)
        VALUES (@commande_id, LTRIM(RTRIM(@transporteur)), LTRIM(RTRIM(@numero_suivi)), dbo.fn_auteur());
        SET @livraison_id = SCOPE_IDENTITY();

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @livraison_id = NULL;
        IF ERROR_NUMBER() IN (2601, 2627)
            THROW 50101, N'RG-29 : ce numéro de suivi existe déjà pour ce transporteur.', 1;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   2) Réception d'un colis ; le dernier colis reçu clôt la commande
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_confirmer_reception
    @livraison_id      BIGINT,
    @commande_cloturee BIT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @commande_id BIGINT, @statut_liv VARCHAR(10), @statut_cmd VARCHAR(12);
    SET @commande_cloturee = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @commande_id = commande_id, @statut_liv = statut_livraison
        FROM dbo.Livraison WHERE livraison_id = @livraison_id;

        IF @commande_id IS NULL THROW 50110, N'Livraison inexistante.', 1;
        IF @statut_liv = 'Recue'
            THROW 50111, N'RG-28 : ce colis est déjà reçu ; il ne peut pas être livré à nouveau.', 1;

        SELECT @statut_cmd = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @statut_cmd <> 'Expediee'
            THROW 50112, N'RG-10 : la commande n''est pas au statut Expediee ; réception impossible.', 1;

        -- le WHERE relit l'état une fois le verrou obtenu : un colis ne peut être reçu qu'une fois
        UPDATE dbo.Livraison
        SET statut_livraison = 'Recue', date_reception = SYSUTCDATETIME()
        WHERE livraison_id = @livraison_id AND statut_livraison = 'Expediee';
        IF @@ROWCOUNT <> 1
            THROW 50111, N'RG-28 : ce colis est déjà reçu ; il ne peut pas être livré à nouveau.', 1;

        -- RG-10 : plus aucun colis en route => la commande est livrée
        IF NOT EXISTS (SELECT 1 FROM dbo.Livraison WHERE commande_id = @commande_id AND statut_livraison <> 'Recue')
        BEGIN
            EXEC sys.sp_set_session_context @key = N'motif', @value = N'Dernier colis reçu';
            UPDATE dbo.Commande SET statut_commande = 'Livree' WHERE commande_id = @commande_id;
            EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;
            SET @commande_cloturee = 1;
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;
        SET @commande_cloturee = 0;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   3) Réapprovisionnement du stock
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_reapprovisionner
    @produit_id  INT,
    @quantite    INT,
    @stock_apres INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();
    DECLARE @maj TABLE (stock_disponible INT NOT NULL);
    SET @stock_apres = NULL;

    IF @quantite IS NULL OR @quantite <= 0
        THROW 50120, N'RG-27 : un réapprovisionnement exige une quantité strictement positive.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.Produit
        SET stock_disponible = stock_disponible + @quantite
        OUTPUT inserted.stock_disponible INTO @maj (stock_disponible)
        WHERE produit_id = @produit_id;

        IF NOT EXISTS (SELECT 1 FROM @maj) THROW 50121, N'Produit inexistant.', 1;

        INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, auteur)
        VALUES (@produit_id, NULL, 'Reappro', @quantite, @auteur);

        SELECT @stock_apres = stock_disponible FROM @maj;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @stock_apres = NULL;
        THROW;
    END CATCH;
END;
GO

-- ------------------------------------------------------------ Vérifications
-- 1) 9 procédures usp_ dans le schéma api (6 de 06_procedures.sql + 3 ici)
SELECT p.name AS procedure_name
FROM sys.procedures AS p
WHERE p.schema_id = SCHEMA_ID(N'api') AND p.name LIKE N'usp[_]%'
ORDER BY p.name;
GO

-- 2) Chaîne logistique complète dans une transaction annulée (la base n'est pas modifiée).
--    Les REFUS (RG-27, RG-28, RG-29, RG-17) sont testés à l'étape 8, une transaction par test.
SET NOCOUNT ON;
DECLARE @R TABLE (id INT IDENTITY(1,1), controle NVARCHAR(120), attendu VARCHAR(40), obtenu VARCHAR(60), verdict VARCHAR(6));
DECLARE @panier api.type_ligne_panier;
DECLARE @c INT, @a INT, @cat INT, @pid INT, @cmd BIGINT, @l1 BIGINT, @l2 BIGINT, @k INT, @stock INT,
        @tot DECIMAL(12,2), @reste DECIMAL(12,2), @clot BIT, @st VARCHAR(12);

BEGIN TRY
    BEGIN TRAN;
    EXEC sys.sp_set_session_context @key = N'auteur', @value = N'smoke_test';

    SELECT TOP (1) @c = c.client_id, @a = a.adresse_id
    FROM dbo.Client AS c JOIN dbo.Adresse AS a ON a.client_id = c.client_id
    WHERE c.statut_compte = 'Actif' ORDER BY a.adresse_id;
    SELECT TOP (1) @cat = categorie_id FROM dbo.Categorie ORDER BY categorie_id;

    INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
    VALUES (@cat, 'SMK-LOG', N'Article de test logistique', 10.03, 20.00, 0, 1);
    SET @pid = SCOPE_IDENTITY();

    EXEC api.usp_reapprovisionner @produit_id = @pid, @quantite = 10, @stock_apres = @stock OUTPUT;
    INSERT @R VALUES (N'RG-27 : réapprovisionnement de 10 sur un stock de 0', '10', CONVERT(VARCHAR(60), @stock), IIF(@stock = 10, 'OK', 'ÉCHEC'));

    SELECT @k = COUNT(*) FROM dbo.MouvementStock
    WHERE produit_id = @pid AND type_mouvement = 'Reappro' AND delta_quantite = 10 AND commande_id IS NULL AND auteur = N'smoke_test';
    INSERT @R VALUES (N'RG-24 : mouvement Reappro tracé avec son auteur', '1', CONVERT(VARCHAR(60), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

    INSERT @panier (produit_id, quantite) VALUES (@pid, 2);
    EXEC api.usp_creer_commande @client_id = @c, @adresse_livraison_id = @a, @adresse_facturation_id = @a,
                                @lignes = @panier, @commande_id = @cmd OUTPUT;
    SELECT @tot = SUM(montant_ttc) FROM dbo.LigneCommande WHERE commande_id = @cmd;
    EXEC api.usp_enregistrer_paiement @commande_id = @cmd, @fournisseur_psp = 'SMK_PSP', @reference_transaction = N'SMK-LOG-1',
                                      @montant = @tot, @statut_paiement = 'Valide', @reste_a_payer = @reste OUTPUT;
    EXEC api.usp_changer_statut @commande_id = @cmd, @nouveau_statut = 'Payee';
    EXEC api.usp_changer_statut @commande_id = @cmd, @nouveau_statut = 'Preparee';

    EXEC api.usp_enregistrer_livraison @commande_id = @cmd, @transporteur = 'AMANA', @numero_suivi = 'SMK-SUIVI-1', @livraison_id = @l1 OUTPUT;
    EXEC api.usp_enregistrer_livraison @commande_id = @cmd, @transporteur = 'AMANA', @numero_suivi = 'SMK-SUIVI-2', @livraison_id = @l2 OUTPUT;
    SELECT @k = COUNT(*) FROM dbo.Livraison WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-10 : deux colis enregistrés pour une même commande', '2', CONVERT(VARCHAR(60), @k), IIF(@k = 2, 'OK', 'ÉCHEC'));

    EXEC api.usp_changer_statut @commande_id = @cmd, @nouveau_statut = 'Expediee';
    SELECT @st = statut_commande FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-17 : expédition acceptée avec livraisons associées', 'Expediee', @st, IIF(@st = 'Expediee', 'OK', 'ÉCHEC'));

    EXEC api.usp_confirmer_reception @livraison_id = @l1, @commande_cloturee = @clot OUTPUT;
    SELECT @st = statut_commande FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-10 : 1er colis reçu, la commande reste Expediee', 'Expediee / 0', CONCAT(@st, ' / ', @clot), IIF(@st = 'Expediee' AND @clot = 0, 'OK', 'ÉCHEC'));

    EXEC api.usp_confirmer_reception @livraison_id = @l2, @commande_cloturee = @clot OUTPUT;
    SELECT @st = statut_commande FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-10 : dernier colis reçu, la commande passe à Livree', 'Livree / 1', CONCAT(@st, ' / ', @clot), IIF(@st = 'Livree' AND @clot = 1, 'OK', 'ÉCHEC'));

    SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande
    WHERE commande_id = @cmd AND nouveau_statut = 'Livree' AND motif = N'Dernier colis reçu' AND auteur = N'smoke_test';
    INSERT @R VALUES (N'RG-07 : clôture tracée avec son motif et son auteur', '1', CONVERT(VARCHAR(60), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

    ROLLBACK TRAN;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    INSERT @R VALUES (N'Erreur pendant le scénario', 'aucune', LEFT(CONCAT(ERROR_NUMBER(), N' : ', ERROR_MESSAGE()), 60), 'ÉCHEC');
END CATCH;
EXEC sys.sp_set_session_context @key = N'auteur', @value = NULL;

SELECT id, controle, attendu, obtenu, verdict FROM @R ORDER BY id;
SELECT COUNT(*) AS nb_tests, SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok, SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs FROM @R;
GO
