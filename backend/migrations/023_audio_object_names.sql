-- Migration: 023_audio_object_names
--
-- 005 let a user write any name under their own folder, subfolders included. Account
-- deletion listed only the top level, found a folder it could not remove, and gave up,
-- so a single nested upload made the account impossible to delete. Uploads and renames
-- are now held to the one shape the apps write: <user id>/<note id>.m4a. Older iOS
-- builds wrote the note id in uppercase, as 014 notes. The user id is compared exactly,
-- because the owner's other policies and the deletion's listing are case-sensitive.

DROP POLICY IF EXISTS storage_audio_insert ON storage.objects;
CREATE POLICY storage_audio_insert ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'loci-audio'
        AND name ~ ('^' || (SELECT public.current_user_id())::text
                    || '/[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}[.]m4a$')
    );

-- Without WITH CHECK the USING clause applied to the new name too, and a move into a
-- subfolder passed it.
DROP POLICY IF EXISTS storage_audio_update_own ON storage.objects;
CREATE POLICY storage_audio_update_own ON storage.objects
    FOR UPDATE TO authenticated
    USING (
        bucket_id = 'loci-audio'
        AND (storage.foldername(name))[1] = (SELECT public.current_user_id())::text
    )
    WITH CHECK (
        bucket_id = 'loci-audio'
        AND name ~ ('^' || (SELECT public.current_user_id())::text
                    || '/[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}[.]m4a$')
    );
