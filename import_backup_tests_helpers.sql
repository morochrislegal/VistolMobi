-- Builds the canonical test payload with a fresh set of deterministic UUIDs.
-- Property/stage/tag/inspection references are UUIDs, exactly like the
-- real producer (mapStateToRows) emits them.
CREATE OR REPLACE FUNCTION test_payload()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'code', 'IMV-TEST-001',
      'address', 'Rua Teste, 123',
      'city', 'Sao Paulo',
      'state', 'SP',
      'zip_code', '01234-567',
      'name', 'Imovel Teste',
      'type', 'Residencial',
      'details', jsonb_build_object('contractCode', 'CTR-001', 'building', 'Ed. Teste', 'apartment', '101'),
      'legal', '{}'::jsonb,
      'version', 1)),
    'stages', jsonb_build_array(jsonb_build_object(
      'id', 'b0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'name', 'Rascunho',
      'description', 'Etapa inicial',
      'display_order', 0,
      'is_default', true,
      'axis', 'normal',
      'days', 0,
      'color', '#7890a6',
      'version', 1)),
    'tags', jsonb_build_array(jsonb_build_object(
      'id', 'c0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'name', 'Urgente',
      'color', 'red',
      'category', 'Prioridade',
      'version', 1)),
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'property_id', 'a0000000-0000-4000-8000-000000000001',
      'inspector_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'assigned_to', NULL,
      'stage_id', 'b0000000-0000-4000-8000-000000000001',
      'title', 'Vistoria Teste',
      'description', 'Descricao teste',
      'inspection_date', '2026-01-15',
      'axis', 'normal',
      'status', 'rascunho',
      'review_status', 'pendente',
      'legal', '{}'::jsonb,
      'maintenance', '{}'::jsonb,
      'notification_last_sent_at', NULL,
      'details', jsonb_build_object('type', 'Saida', 'owner', '', 'due', ''),
      'version', 1)),
    'inspection_tags', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'tag_id', 'c0000000-0000-4000-8000-000000000001')),
    'inspection_rooms', jsonb_build_array(jsonb_build_object(
      'id', 'e0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'name', 'Sala',
      'description', 'Sala de estar',
      'display_order', 0)),
    'inspection_items', jsonb_build_array(jsonb_build_object(
      'id', 'f0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'room_id', 'e0000000-0000-4000-8000-000000000001',
      'name', 'Piso',
      'description', 'Piso de madeira',
      'condition', 'Bom',
      'photos', '[]'::jsonb,
      'note', 'Sem avarias')),
    'inspection_stage_history', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'from_stage_id', NULL,
      'to_stage_id', 'b0000000-0000-4000-8000-000000000001',
      'changed_by', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'changed_at', '2026-01-10T10:00:00Z',
      'note', 'Criacao')),
    'inspection_route_history', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'from_user_id', NULL,
      'to_user_id', NULL,
      'routed_by', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'routed_at', '2026-01-10T10:00:00Z',
      'from_axis', 'normal',
      'from_stage', '',
      'to_axis', 'normal',
      'to_stage', 'Rascunho',
      'note', 'Atribuicao inicial')),
    'notification_configs', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'in_app_enabled', true,
      'email_enabled', false,
      'email_recipients', '[]'::jsonb,
      'push_enabled', false,
      'config', jsonb_build_object('defaultDaysByType', jsonb_build_object('Saida', 30)),
      'version', 1)),
    'archived_entries', jsonb_build_array(jsonb_build_object(
      'id', 'a9000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'payload', jsonb_build_object('test', 'data'),
      'created_at', '2026-01-01T00:00:00Z',
      'updated_at', '2026-01-01T00:00:00Z'))
  );
$$;-- Valid 64-char lowercase hex SHA-256
CREATE OR REPLACE FUNCTION test_hash_a() RETURNS text LANGUAGE sql AS $$
  SELECT 'a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3';
$$;CREATE OR REPLACE FUNCTION test_hash_b() RETURNS text LANGUAGE sql AS $$
  SELECT 'b776a56031533f0e528f5978f0d5fc9b15b2c4a002fb1f0a1f9f7a8f8b3c4d5e';
$$;CREATE OR REPLACE FUNCTION test_hash_c() RETURNS text LANGUAGE sql AS $$
  SELECT 'c887b67142644f1f63906a89f1e6bd0c26c3a5b113bc2a1b2a0a8a9b9a0b1c2d3';
$$;-- Payload with an unresolvable property reference (missing parent).
CREATE OR REPLACE FUNCTION test_payload_bad_parent()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', '[]'::jsonb,
    'stages', '[]'::jsonb,
    'tags', '[]'::jsonb,
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-0000000000ff',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'property_id', 'NONEXISTENT-CODE',
      'inspector_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'stage_id', NULL,
      'title', 'Bad',
      'description', '',
      'inspection_date', '2026-01-15',
      'axis', 'normal',
      'status', 'rascunho',
      'review_status', 'pendente',
      'legal', '{}'::jsonb,
      'maintenance', '{}'::jsonb,
      'details', '{}'::jsonb,
      'version', 1)),
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;-- Payload that tries to inject a foreign organization_id.
CREATE OR REPLACE FUNCTION test_payload_wrong_org()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000002',
      'organization_id', '22222222-2222-2222-2222-222222222222',
      'code', 'IMV-HIJACK-001',
      'address', 'Hijack St',
      'city', 'SP', 'state', 'SP', 'zip_code', '00000-000',
      'name', 'Hijack', 'type', '', 'details', '{}'::jsonb,
      'legal', '{}'::jsonb, 'version', 1)),
    'stages', '[]'::jsonb,
    'tags', '[]'::jsonb,
    'inspections', '[]'::jsonb,
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;-- The canonical payload with the organization_id stripped from every row,
-- so it can be imported into org B without inheriting org A's ids.
CREATE OR REPLACE FUNCTION test_payload_reorg()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000001',
      'code', 'IMV-TEST-001',
      'address', 'Rua Teste, 123', 'city', 'Sao Paulo', 'state', 'SP', 'zip_code', '01234-567',
      'name', 'Imovel Teste', 'type', 'Residencial',
      'details', '{}'::jsonb, 'legal', '{}'::jsonb, 'version', 1)),
    'stages', jsonb_build_array(jsonb_build_object(
      'id', 'b0000000-0000-4000-8000-000000000001',
      'name', 'Rascunho', 'description', 'Etapa inicial', 'display_order', 0,
      'is_default', true, 'axis', 'normal', 'days', 0, 'color', '#7890a6', 'version', 1)),
    'tags', jsonb_build_array(jsonb_build_object(
      'id', 'c0000000-0000-4000-8000-000000000001',
      'name', 'Urgente', 'color', 'red', 'category', 'Prioridade', 'version', 1)),
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-000000000001',
      'property_id', 'a0000000-0000-4000-8000-000000000001',
      'inspector_id', 'dddddddd-dddd-dddd-dddd-dddddddddddd',
      'stage_id', 'b0000000-0000-4000-8000-000000000001',
      'title', 'Vistoria Teste', 'description', 'Descricao teste',
      'inspection_date', '2026-01-15', 'axis', 'normal', 'status', 'rascunho',
      'review_status', 'pendente', 'legal', '{}'::jsonb, 'maintenance', '{}'::jsonb,
      'details', '{}'::jsonb, 'version', 1)),
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;