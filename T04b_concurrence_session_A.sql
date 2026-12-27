/* ============================================================================
   T04b_concurrence_session_A.sql : FENÊTRE 1 (session A, la 1re acheteuse)
   À lancer EN PREMIER (après T04a). Elle réserve le dernier article CONC-A puis GARDE sa transaction
   ouverte : les verrous du produit restent posés. Elle surveille alors, jusqu'à 2 minutes, l'arrivée d'une
   session bloquée derrière elle (sys.dm_exec_requests.blocking_session_id) : c'est la PREUVE que la
   session B attend réellement. Dès qu'elle voit B bloquée, elle patiente 4 secondes de plus puis valide.
   Pendant ce temps, lancer T04c dans l'autre fenêtre : aucune contrainte de délai (2 minutes).
   Résultat attendu : réservation acceptée, session_bloquee_detectee = oui.
   ============================================================================ */
USE AtlasBoutique;
SET NOCOUNT ON;

DECLARE @c INT, @a INT, @pa INT, @cmd BIGINT, @t0 DATETIME2(3) = SYSUTCDATETIME();
DECLARE @essais INT = 0, @bloquee BIT = 0;
DECLARE @panier api.type_ligne_panier;

SELECT TOP (1) @c = cl.client_id, @a = ad.adresse_id
FROM dbo.Client AS cl JOIN dbo.Adresse AS ad ON ad.client_id = cl.client_id
WHERE cl.statut_compte = 'Actif' ORDER BY ad.adresse_id;
SELECT @pa = produit_id FROM dbo.Produit WHERE sku = 'CONC-A';
INSERT @panier (produit_id, quantite) VALUES (@pa, 1);

EXEC sys.sp_set_session_context @key = N'auteur', @value = N'session_A';

BEGIN TRANSACTION;
    EXEC api.usp_creer_commande @c, @a, @a, @panier, @cmd OUTPUT;
    RAISERROR(N'Session A : dernier article réservé (commande %I64d). Verrou conservé : lancez T04c dans l''autre fenêtre (2 minutes maximum).', 0, 1, @cmd) WITH NOWAIT;

    -- attend qu'une autre session soit bloquée derrière celle-ci
    WHILE @essais < 600
      AND NOT EXISTS (SELECT 1 FROM sys.dm_exec_requests AS r WHERE r.blocking_session_id = @@SPID)
    BEGIN
        WAITFOR DELAY '00:00:00.200';
        SET @essais += 1;
    END;

    IF EXISTS (SELECT 1 FROM sys.dm_exec_requests AS r WHERE r.blocking_session_id = @@SPID)
    BEGIN
        SET @bloquee = 1;
        RAISERROR(N'Session A : une session est bloquée derrière moi. Je valide dans 4 secondes.', 0, 1) WITH NOWAIT;
        WAITFOR DELAY '00:00:04';
    END;
COMMIT TRANSACTION;

SELECT N'Session A' AS session, @cmd AS commande_id, N'réservation acceptée' AS resultat,
       IIF(@bloquee = 1, N'oui', N'non : T04c lancée trop tard, recommencer') AS session_bloquee_detectee,
       DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME()) AS duree_ms;
