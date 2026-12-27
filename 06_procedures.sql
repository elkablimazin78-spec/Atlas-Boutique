/* ============================================================================
   06_procedures.sql : procédures transactionnelles du schéma api (étape 7b)
   Prérequis : 02_tables, 04_vues, 05_fonctions, 07_triggers exécutés ; jeu de données 09 chargé.
   Rejouable : oui (CREATE OR ALTER ; séquence et type créés seulement s'ils n'existent pas).

   Procédures (6) :
     api.usp_creer_commande          RG-05, RG-06, RG-13, RG-22  réservation indivisible du panier
     api.usp_enregistrer_paiement    RG-08, RG-09, RG-15, RG-18  encaissement / tentative refusée
     api.usp_changer_statut          RG-07, RG-10, RG-15, RG-16, RG-17  transitions contrôlées
     api.usp_annuler_commande        RG-12, RG-20, RG-26         remise en stock, suivi de remboursement
     api.usp_enregistrer_remboursement   RG-19, RG-20            remboursement borné
     api.usp_confirmer_remboursement     RG-20                   confirmation par le prestataire
   (La logistique : livraisons, réception des colis, réapprovisionnement, vient à l'étape 7c.)

   CHOIX DE CONCEPTION (justification / alternative écartée)
   1) Réservation du stock par UN SEUL UPDATE conditionnel ensembliste
      (WHERE stock_disponible >= quantité), dont la clause OUTPUT capture le prix et la TVA au
      moment exact de la réservation (RG-05). Si une ligne manque, tout le panier est annulé
      (réservation indivisible). Pendant l'UPDATE la ligne produit est verrouillée : un second
      acheteur attend la fin de la 1re transaction, relit le stock validé, puis est refusé.
      Alternative écartée : SELECT ... WITH (UPDLOCK, HOLDLOCK) puis UPDATE : deux étapes,
      verrous de plage plus larges, plus de blocage, et prix lu séparément de la réservation.
   2) Ordre de verrouillage : le panier est un paramètre table indexé par produit_id ; les
      produits sont donc traités en ordre croissant, ce qui évite l'interblocage entre deux
      paniers aux mêmes produits. L'application peut rejouer une transaction victime (erreur 1205).
   3) Paiement, changement de statut et annulation commencent par verrouiller la ligne de
      la commande (UPDLOCK, HOLDLOCK) : deux opérations concurrentes sur la même commande
      sont sérialisées (solde cohérent, annulation répétée sans double remise en stock : RG-26).
      Alternative écartée : isolation SERIALIZABLE sur toute la procédure (blocages plus larges)
      ou verrou optimiste par rowversion (colonne absente du modèle validé au livrable 2).
   4) Les procédures ÉCRIVENT, les vues LISENT : pas de jeu de résultats, seulement des
      paramètres OUTPUT utiles. Alternative écartée : renvoyer des SELECT : l'interface
      d'écriture serait couplée au format de lecture.
   5) L'annulation passe par sa propre procédure : usp_changer_statut refuse 'Annulee',
      car l'annulation exige la remise en stock et le suivi de remboursement (RG-12, RG-20).
   6) Numéro de commande par SEQUENCE (préfixe WEB-, distinct des numéros CMD- du jeu de
      données). Alternatives écartées : MAX(numero)+1 (course entre sessions) ; numéro dérivé
      de l'IDENTITY après insertion (une écriture de plus). Des trous de numérotation sont
      possibles (cache de séquence) : c'est sans importance, l'unicité reste garantie.
   7) Tolérance d'arrondi RG-15 (hypothèse H-03) : 0,01 MAD, soit un centime, plus petite
      unité du dirham. Constante @tolerance déclarée dans usp_enregistrer_paiement,
      usp_changer_statut, usp_annuler_commande, usp_enregistrer_remboursement et
      usp_confirmer_remboursement. Alternative écartée : aucune tolérance (rejet pour un
      centime d'écart d'arrondi) ou tolérance large (un vrai manquant passerait).
   8) Erreurs : SET XACT_ABORT ON, TRY/CATCH, ROLLBACK si une transaction est ouverte, puis
      THROW pour que l'appelant voie l'erreur d'origine. Codes applicatifs 50040 à 50091 :
        50040 panier vide             50041 RG-22 compte non actif    50042 RG-06 stock insuffisant
        50043 adresse invalide        50050 paiement invalide         50051 commande inexistante
        50052 RG-15 dépasse le solde  50053 RG-18 référence en double 50054 commande annulée
        50060 annulation par usp_annuler_commande   50061 RG-16 transition interdite
        50062 commande inexistante    50063 RG-15 règlement incomplet 50064 RG-17 sans livraison
        50065 RG-10 colis non tous reçus   50070 commande inexistante  50071 annulation interdite
        50080 remboursement invalide  50081 RG-19 dépasse l'encaissement  50082 commande inexistante
        50090 paiement inexistant     50091 pas un remboursement en attente
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- Séquence des numéros de commande saisies sur le site
IF OBJECT_ID(N'dbo.seq_numero_commande', N'SO') IS NULL
    CREATE SEQUENCE dbo.seq_numero_commande AS BIGINT START WITH 1 INCREMENT BY 1 CACHE 50;
GO

-- Panier transmis par l'application : un produit une seule fois, quantité strictement positive (RG-14).
-- Les contraintes d'un type table ne peuvent pas être nommées (limite de CREATE TYPE) ; elles ne
-- sont pas des objets persistants de la base : l'exigence de contraintes nommées vise les tables.
IF TYPE_ID(N'api.type_ligne_panier') IS NULL
    CREATE TYPE api.type_ligne_panier AS TABLE
    (
        produit_id INT NOT NULL,
        quantite   INT NOT NULL,
        PRIMARY KEY (produit_id),      -- pas de CONSTRAINT nom dans un type table : syntaxe non permise
        CHECK (quantite > 0)
    );
GO

/* ------------------------------------------------------------------------------------------
   1) Création d'une commande avec réservation ferme du stock
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_creer_commande
    @client_id              INT,
    @adresse_livraison_id   INT,
    @adresse_facturation_id INT,
    @lignes                 api.type_ligne_panier READONLY,
    @commande_id            BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @nb_lignes INT = (SELECT COUNT(*) FROM @lignes);
    DECLARE @msg NVARCHAR(2000), @detail NVARCHAR(1000), @n INT, @seq BIGINT, @numero VARCHAR(20);
    DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();
    DECLARE @res TABLE (produit_id INT NOT NULL PRIMARY KEY, quantite INT NOT NULL,
                        prix_ht DECIMAL(12,2) NOT NULL, taux_tva DECIMAL(5,2) NOT NULL);

    SET @commande_id = NULL;
    IF @nb_lignes = 0 THROW 50040, N'Panier vide : au moins une ligne est exigée.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- RG-22 : seul un compte actif peut commander
        IF NOT EXISTS (SELECT 1 FROM dbo.Client WHERE client_id = @client_id AND statut_compte = 'Actif')
            THROW 50041, N'RG-22 : client inexistant, suspendu ou inactif : commande refusée.', 1;

        -- les deux adresses doivent appartenir au client (RG-02, RG-13)
        IF (SELECT COUNT(DISTINCT adresse_id) FROM dbo.Adresse
            WHERE client_id = @client_id
              AND adresse_id IN (@adresse_livraison_id, @adresse_facturation_id))
           < CASE WHEN @adresse_livraison_id = @adresse_facturation_id THEN 1 ELSE 2 END
            THROW 50043, N'Adresse de livraison ou de facturation inconnue pour ce client.', 1;

        -- RG-06 : réservation indivisible, en une instruction ; OUTPUT fige prix et TVA (RG-05)
        UPDATE p
        SET stock_disponible = p.stock_disponible - l.quantite
        OUTPUT inserted.produit_id, l.quantite, inserted.prix_ht_actuel, inserted.taux_tva_actuel
          INTO @res (produit_id, quantite, prix_ht, taux_tva)
        FROM dbo.Produit AS p
        JOIN @lignes     AS l ON l.produit_id = p.produit_id
        WHERE p.est_actif = 1
          AND p.stock_disponible >= l.quantite;

        IF (SELECT COUNT(*) FROM @res) < @nb_lignes
        BEGIN
            SELECT @detail = STRING_AGG(CONVERT(NVARCHAR(60), COALESCE(p.sku, CONCAT('#', l.produit_id))), N', ')
            FROM @lignes AS l
            LEFT JOIN dbo.Produit AS p ON p.produit_id = l.produit_id
            WHERE NOT EXISTS (SELECT 1 FROM @res AS r WHERE r.produit_id = l.produit_id);
            SET @msg = CONCAT(N'RG-06 : stock insuffisant ou produit retiré de la vente (', @detail,
                              N'). Aucune quantité n''a été réservée.');
            THROW 50042, @msg, 1;
        END;

        -- numéro lisible et unique
        SET @seq = NEXT VALUE FOR dbo.seq_numero_commande;
        SET @numero = CONCAT('WEB-', YEAR(SYSUTCDATETIME()), '-', RIGHT(CONCAT('00000000', @seq), 8));

        -- RG-13 : instantané des deux adresses
        INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande,
                             snap_liv_ligne1, snap_liv_ligne2, snap_liv_code_postal, snap_liv_ville, snap_liv_pays,
                             snap_fact_ligne1, snap_fact_ligne2, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
        SELECT @client_id, @adresse_livraison_id, @adresse_facturation_id, @numero,
               al.ligne1, al.ligne2, al.code_postal, al.ville, al.pays,
               af.ligne1, af.ligne2, af.code_postal, af.ville, af.pays
        FROM dbo.Adresse AS al
        CROSS JOIN dbo.Adresse AS af
        WHERE al.adresse_id = @adresse_livraison_id
          AND af.adresse_id = @adresse_facturation_id;
        SET @commande_id = SCOPE_IDENTITY();

        -- RG-05 : prix et TVA figés dans les lignes ; montants calculés par le moteur (RG-14)
        INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva)
        SELECT @commande_id, r.produit_id, r.quantite, r.prix_ht, r.taux_tva
        FROM @res AS r;

        -- traçabilité du stock (RG-24) : même transaction que la réservation
        INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, auteur)
        SELECT r.produit_id, @commande_id, 'Reservation', -r.quantite, @auteur
        FROM @res AS r;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @commande_id = NULL;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   2) Enregistrement d'un encaissement (accepté ou refusé par le prestataire)
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_enregistrer_paiement
    @commande_id           BIGINT,
    @fournisseur_psp       VARCHAR(40),
    @reference_transaction NVARCHAR(120),
    @montant               DECIMAL(12,2),
    @statut_paiement       VARCHAR(10),      -- issue communiquée par le prestataire : Valide ou Refuse
    @reste_a_payer         DECIMAL(12,2) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tolerance DECIMAL(12,2) = 0.01;   -- H-03 : un centime
    DECLARE @statut_cmd VARCHAR(12), @total DECIMAL(12,2), @encaisse DECIMAL(12,2);

    IF @statut_paiement IS NULL OR @statut_paiement NOT IN ('Valide', 'Refuse')
        THROW 50050, N'Statut de paiement attendu : Valide ou Refuse (issue du prestataire).', 1;
    IF @montant IS NULL OR @montant <= 0
        THROW 50050, N'RG-14 : le montant d''un paiement doit être strictement positif.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @statut_cmd = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @statut_cmd IS NULL THROW 50051, N'Commande inexistante.', 1;
        IF @statut_cmd = 'Annulee' THROW 50054, N'Encaissement refusé : la commande est annulée.', 1;

        SELECT @total = COALESCE(SUM(montant_ttc), 0)
        FROM dbo.LigneCommande WHERE commande_id = @commande_id;

        SELECT @encaisse = COALESCE(SUM(CASE WHEN type_operation = 'Encaissement' THEN montant ELSE -montant END), 0)
        FROM dbo.Paiement
        WHERE commande_id = @commande_id AND statut_paiement = 'Valide';

        -- RG-15 : un encaissement validé ne dépasse pas le solde exigible
        IF @statut_paiement = 'Valide' AND @montant > (@total - @encaisse) + @tolerance
            THROW 50052, N'RG-15 : l''encaissement dépasse le solde exigible de la commande.', 1;

        -- RG-08 / RG-09 : seule la référence du prestataire est conservée, jamais de numéro de carte
        INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp,
                             reference_transaction, montant, date_reglement, auteur)
        VALUES (@commande_id, 'Encaissement', @statut_paiement, @fournisseur_psp,
                @reference_transaction, @montant,
                CASE WHEN @statut_paiement = 'Valide' THEN SYSUTCDATETIME() END, dbo.fn_auteur());

        IF @statut_paiement = 'Valide' SET @encaisse = @encaisse + @montant;   -- un refus n'augmente pas l'encaissé
        SET @reste_a_payer = @total - @encaisse;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @reste_a_payer = NULL;
        IF ERROR_NUMBER() IN (2601, 2627)
            THROW 50053, N'RG-18 : cette référence de transaction existe déjà pour ce prestataire.', 1;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   3) Changement de statut contrôlé (hors annulation)
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_changer_statut
    @commande_id    BIGINT,
    @nouveau_statut VARCHAR(12),
    @motif          NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tolerance DECIMAL(12,2) = 0.01;   -- H-03 : un centime
    DECLARE @ancien VARCHAR(12), @total DECIMAL(12,2), @encaisse DECIMAL(12,2);

    IF @nouveau_statut = 'Annulee'
        THROW 50060, N'Utilisez api.usp_annuler_commande : l''annulation exige la remise en stock (RG-12) et le suivi du remboursement (RG-20).', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @ancien = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @ancien IS NULL THROW 50062, N'Commande inexistante.', 1;

        -- RG-16 : transition présente dans le graphe (le trigger refait ce contrôle pour tout UPDATE direct)
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_transitions_autorisees() AS t
                       WHERE t.ancien_statut = @ancien AND t.nouveau_statut = @nouveau_statut)
            THROW 50061, N'RG-16 : transition de statut interdite par le graphe des états.', 1;

        -- RG-15 : Payee et Preparee exigent un règlement intégral (cumul net des paiements validés)
        IF @nouveau_statut IN ('Payee', 'Preparee')
        BEGIN
            SELECT @total = COALESCE(SUM(montant_ttc), 0)
            FROM dbo.LigneCommande WHERE commande_id = @commande_id;

            SELECT @encaisse = COALESCE(SUM(CASE WHEN type_operation = 'Encaissement' THEN montant ELSE -montant END), 0)
            FROM dbo.Paiement
            WHERE commande_id = @commande_id AND statut_paiement = 'Valide';

            IF @total <= 0 OR @total - @encaisse > @tolerance
                THROW 50063, N'RG-15 : règlement incomplet : le cumul net des paiements validés ne couvre pas le montant dû.', 1;
        END;

        -- RG-17 : expédition seulement avec au moins une livraison (transporteur et suivi sont NOT NULL)
        IF @nouveau_statut = 'Expediee'
           AND NOT EXISTS (SELECT 1 FROM dbo.Livraison WHERE commande_id = @commande_id)
            THROW 50064, N'RG-17 : aucune livraison (transporteur et numéro de suivi) n''est associée à la commande.', 1;

        -- RG-10 : la commande n'est livrée que lorsque tous les colis sont reçus
        IF @nouveau_statut = 'Livree'
           AND (NOT EXISTS (SELECT 1 FROM dbo.Livraison WHERE commande_id = @commande_id)
                OR EXISTS (SELECT 1 FROM dbo.Livraison WHERE commande_id = @commande_id AND statut_livraison <> 'Recue'))
            THROW 50065, N'RG-10 : tous les colis ne sont pas reçus.', 1;

        EXEC sys.sp_set_session_context @key = N'motif', @value = @motif;   -- lu par trg_Commande_statut
        UPDATE dbo.Commande SET statut_commande = @nouveau_statut WHERE commande_id = @commande_id;
        EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   4) Annulation : remise en stock, suivi du remboursement, idempotence
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_annuler_commande
    @commande_id  BIGINT,
    @motif        NVARCHAR(200) = NULL,
    @deja_annulee BIT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tolerance DECIMAL(12,2) = 0.01;   -- H-03 : un centime
    DECLARE @statut VARCHAR(12), @net DECIMAL(12,2);
    DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();

    SET @deja_annulee = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @statut = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @statut IS NULL THROW 50070, N'Commande inexistante.', 1;

        -- RG-26 : annulation rejouée = aucune seconde remise en stock
        IF @statut = 'Annulee'
        BEGIN
            SET @deja_annulee = 1;
            COMMIT TRANSACTION;
            RETURN;
        END;

        IF @statut IN ('Expediee', 'Livree')
            THROW 50071, N'RG-16 : annulation interdite dès l''expédition.', 1;

        SELECT @net = COALESCE(SUM(CASE WHEN type_operation = 'Encaissement' THEN montant ELSE -montant END), 0)
        FROM dbo.Paiement
        WHERE commande_id = @commande_id AND statut_paiement = 'Valide';

        -- RG-20 : l'annulation lève seulement l'indicateur ; le remboursement est une opération distincte
        EXEC sys.sp_set_session_context @key = N'motif', @value = @motif;
        UPDATE dbo.Commande
        SET statut_commande = 'Annulee',
            remboursement_requis = CASE WHEN @net > @tolerance THEN 1 ELSE 0 END
        WHERE commande_id = @commande_id;
        EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;

        -- RG-12 : remise en stock ensembliste, tracée par un mouvement de restitution
        UPDATE p
        SET stock_disponible = p.stock_disponible + lc.quantite
        FROM dbo.Produit        AS p
        JOIN dbo.LigneCommande  AS lc ON lc.produit_id = p.produit_id
        WHERE lc.commande_id = @commande_id;

        INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, auteur)
        SELECT lc.produit_id, lc.commande_id, 'Restitution', lc.quantite, @auteur
        FROM dbo.LigneCommande AS lc
        WHERE lc.commande_id = @commande_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        EXEC sys.sp_set_session_context @key = N'motif', @value = NULL;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   5) Enregistrement d'un remboursement (borné par l'encaissement net validé)
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_enregistrer_remboursement
    @commande_id           BIGINT,
    @fournisseur_psp       VARCHAR(40),
    @reference_transaction NVARCHAR(120),
    @montant               DECIMAL(12,2),
    @statut_paiement       VARCHAR(10) = 'Valide',   -- Valide (confirmé) ou EnAttente (déclenché)
    @paiement_id           BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tolerance DECIMAL(12,2) = 0.01;   -- H-03 : un centime
    DECLARE @statut_cmd VARCHAR(12), @enc DECIMAL(12,2), @remb DECIMAL(12,2), @remb_valide DECIMAL(12,2);

    SET @paiement_id = NULL;
    IF @statut_paiement IS NULL OR @statut_paiement NOT IN ('Valide', 'EnAttente')
        THROW 50080, N'Statut de remboursement attendu : Valide ou EnAttente.', 1;
    IF @montant IS NULL OR @montant <= 0
        THROW 50080, N'RG-14 : le montant d''un remboursement doit être strictement positif.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @statut_cmd = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        IF @statut_cmd IS NULL THROW 50082, N'Commande inexistante.', 1;

        SELECT @enc  = COALESCE(SUM(CASE WHEN type_operation = 'Encaissement'  AND statut_paiement = 'Valide' THEN montant END), 0),
               @remb = COALESCE(SUM(CASE WHEN type_operation = 'Remboursement' AND statut_paiement IN ('Valide', 'EnAttente') THEN montant END), 0)
        FROM dbo.Paiement
        WHERE commande_id = @commande_id;

        -- RG-19 : remboursements validés + en attente + celui-ci <= encaissement net validé
        IF @montant > @enc - @remb
            THROW 50081, N'RG-19 : le total des remboursements dépasserait l''encaissement net validé.', 1;

        INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp,
                             reference_transaction, montant, date_reglement, auteur)
        VALUES (@commande_id, 'Remboursement', @statut_paiement, @fournisseur_psp,
                @reference_transaction, @montant,
                CASE WHEN @statut_paiement = 'Valide' THEN SYSUTCDATETIME() END, dbo.fn_auteur());
        SET @paiement_id = SCOPE_IDENTITY();

        -- RG-20 : sur une commande annulée, l'indicateur reste levé tant que le net validé n'est pas rendu
        IF @statut_cmd = 'Annulee'
        BEGIN
            SELECT @remb_valide = COALESCE(SUM(montant), 0)
            FROM dbo.Paiement
            WHERE commande_id = @commande_id AND type_operation = 'Remboursement' AND statut_paiement = 'Valide';

            UPDATE dbo.Commande
            SET remboursement_requis = CASE WHEN @enc - @remb_valide > @tolerance THEN 1 ELSE 0 END
            WHERE commande_id = @commande_id;
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @paiement_id = NULL;
        IF ERROR_NUMBER() IN (2601, 2627)
            THROW 50053, N'RG-18 : cette référence de transaction existe déjà pour ce prestataire.', 1;
        THROW;
    END CATCH;
END;
GO

/* ------------------------------------------------------------------------------------------
   6) Confirmation d'un remboursement déclenché (le prestataire a validé)
   ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE api.usp_confirmer_remboursement
    @paiement_id BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tolerance DECIMAL(12,2) = 0.01;   -- H-03 : un centime
    DECLARE @commande_id BIGINT, @statut_cmd VARCHAR(12), @enc DECIMAL(12,2), @remb_valide DECIMAL(12,2);

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @commande_id = commande_id FROM dbo.Paiement WHERE paiement_id = @paiement_id;
        IF @commande_id IS NULL THROW 50090, N'Paiement inexistant.', 1;

        SELECT @statut_cmd = statut_commande
        FROM dbo.Commande WITH (UPDLOCK, HOLDLOCK)
        WHERE commande_id = @commande_id;

        -- l'état est relu une fois le verrou obtenu : deux confirmations simultanées ne passent pas ensemble
        UPDATE dbo.Paiement
        SET statut_paiement = 'Valide', date_reglement = SYSUTCDATETIME()
        WHERE paiement_id = @paiement_id
          AND type_operation = 'Remboursement' AND statut_paiement = 'EnAttente';
        IF @@ROWCOUNT <> 1
            THROW 50091, N'Ce paiement n''est pas un remboursement en attente de confirmation.', 1;

        IF @statut_cmd = 'Annulee'
        BEGIN
            SELECT @enc = COALESCE(SUM(CASE WHEN type_operation = 'Encaissement'  AND statut_paiement = 'Valide' THEN montant END), 0),
                   @remb_valide = COALESCE(SUM(CASE WHEN type_operation = 'Remboursement' AND statut_paiement = 'Valide' THEN montant END), 0)
            FROM dbo.Paiement
            WHERE commande_id = @commande_id;

            UPDATE dbo.Commande
            SET remboursement_requis = CASE WHEN @enc - @remb_valide > @tolerance THEN 1 ELSE 0 END
            WHERE commande_id = @commande_id;
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- ------------------------------------------------------------ Vérifications
-- 1) Les 6 procédures du schéma api : 6 lignes attendues
SELECT p.name AS procedure_name, SCHEMA_NAME(p.schema_id) AS schema_name
FROM sys.procedures AS p
WHERE p.schema_id = SCHEMA_ID(N'api') AND p.name LIKE N'usp[_]%'
ORDER BY p.name;
GO

-- 2) Scénario témoin du cahier des charges (3 carnets à 10,03 MAD HT, TVA 20 %) de bout en bout
--    dans une transaction annulée : la base n'est pas modifiée. Les essais de REFUS et de
--    concurrence sont faits à l'étape 8.
SET NOCOUNT ON;
DECLARE @R TABLE (id INT IDENTITY(1,1), controle NVARCHAR(120), attendu VARCHAR(40), obtenu VARCHAR(60), verdict VARCHAR(6));
DECLARE @panier api.type_ligne_panier;
DECLARE @c INT, @a INT, @cat INT, @pid INT, @cmd BIGINT, @pay BIGINT, @k INT, @stock INT,
        @tot DECIMAL(12,2), @reste DECIMAL(12,2), @deja BIT, @st VARCHAR(12), @rq BIT;

BEGIN TRY
    BEGIN TRAN;
    EXEC sys.sp_set_session_context @key = N'auteur', @value = N'smoke_test';

    SELECT TOP (1) @c = c.client_id, @a = a.adresse_id
    FROM dbo.Client AS c JOIN dbo.Adresse AS a ON a.client_id = c.client_id
    WHERE c.statut_compte = 'Actif' ORDER BY a.adresse_id;
    SELECT TOP (1) @cat = categorie_id FROM dbo.Categorie ORDER BY categorie_id;

    INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte)
    VALUES (@cat, 'SMK-CARNET', N'Carnet de test', 10.03, 20.00, 5, 1);
    SET @pid = SCOPE_IDENTITY();

    INSERT @panier (produit_id, quantite) VALUES (@pid, 3);
    EXEC api.usp_creer_commande @client_id = @c, @adresse_livraison_id = @a, @adresse_facturation_id = @a,
                                @lignes = @panier, @commande_id = @cmd OUTPUT;

    SELECT @stock = stock_disponible FROM dbo.Produit WHERE produit_id = @pid;
    INSERT @R VALUES (N'RG-06 : stock 5 - 3 réservés', '2', CONVERT(VARCHAR(60), @stock), IIF(@stock = 2, 'OK', 'ÉCHEC'));

    SELECT @tot = SUM(montant_ttc) FROM dbo.LigneCommande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-14 : 3 x 10,03 HT à 20 % = 36,11 TTC (arrondi par ligne)', '36.11', CONVERT(VARCHAR(60), @tot), IIF(@tot = 36.11, 'OK', 'ÉCHEC'));

    SELECT @k = COUNT(*) FROM dbo.MouvementStock WHERE commande_id = @cmd AND type_mouvement = 'Reservation' AND delta_quantite = -3;
    INSERT @R VALUES (N'RG-24 : mouvement de réservation tracé', '1', CONVERT(VARCHAR(60), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

    EXEC api.usp_enregistrer_paiement @commande_id = @cmd, @fournisseur_psp = 'SMK_PSP', @reference_transaction = N'SMK-REF-1',
                                      @montant = 10.00, @statut_paiement = 'Valide', @reste_a_payer = @reste OUTPUT;
    INSERT @R VALUES (N'RG-08 : après 10,00 MAD encaissés, il reste 26,11 MAD', '26.11', CONVERT(VARCHAR(60), @reste), IIF(@reste = 26.11, 'OK', 'ÉCHEC'));

    EXEC api.usp_enregistrer_paiement @commande_id = @cmd, @fournisseur_psp = 'SMK_PSP', @reference_transaction = N'SMK-REF-2',
                                      @montant = 26.11, @statut_paiement = 'Valide', @reste_a_payer = @reste OUTPUT;
    INSERT @R VALUES (N'RG-15 : solde nul après le second paiement', '0.00', CONVERT(VARCHAR(60), @reste), IIF(@reste = 0, 'OK', 'ÉCHEC'));

    EXEC api.usp_changer_statut @commande_id = @cmd, @nouveau_statut = 'Payee', @motif = N'Règlement complet';
    SELECT @st = statut_commande FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-15 / RG-16 : passage à Payee accepté', 'Payee', @st, IIF(@st = 'Payee', 'OK', 'ÉCHEC'));

    SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande WHERE commande_id = @cmd AND auteur = N'smoke_test';
    INSERT @R VALUES (N'RG-07 : création + passage à Payee tracés', '2', CONVERT(VARCHAR(60), @k), IIF(@k = 2, 'OK', 'ÉCHEC'));

    EXEC api.usp_annuler_commande @commande_id = @cmd, @motif = N'Test', @deja_annulee = @deja OUTPUT;
    SELECT @stock = stock_disponible FROM dbo.Produit WHERE produit_id = @pid;
    SELECT @st = statut_commande, @rq = remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-12 : annulation, stock remis à 5', '5', CONVERT(VARCHAR(60), @stock), IIF(@stock = 5 AND @st = 'Annulee', 'OK', 'ÉCHEC'));
    INSERT @R VALUES (N'RG-20 : commande payée annulée, remboursement à suivre', '1', CONVERT(VARCHAR(60), @rq), IIF(@rq = 1, 'OK', 'ÉCHEC'));

    EXEC api.usp_annuler_commande @commande_id = @cmd, @deja_annulee = @deja OUTPUT;
    SELECT @stock = stock_disponible FROM dbo.Produit WHERE produit_id = @pid;
    INSERT @R VALUES (N'RG-26 : annulation rejouée, stock inchangé et deja_annulee = 1', '5 / 1', CONCAT(@stock, ' / ', @deja), IIF(@stock = 5 AND @deja = 1, 'OK', 'ÉCHEC'));

    EXEC api.usp_enregistrer_remboursement @commande_id = @cmd, @fournisseur_psp = 'SMK_PSP', @reference_transaction = N'SMK-RMB-1',
                                           @montant = 36.11, @statut_paiement = 'Valide', @paiement_id = @pay OUTPUT;
    SELECT @rq = remboursement_requis FROM dbo.Commande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-19 / RG-20 : remboursement intégral confirmé, indicateur levé à 0', '0', CONVERT(VARCHAR(60), @rq), IIF(@rq = 0 AND @pay IS NOT NULL, 'OK', 'ÉCHEC'));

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
