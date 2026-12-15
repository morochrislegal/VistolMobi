import { createClient } from "@supabase/supabase-js";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const ALLOWED_ORIGINS = [
  "https://morochrislegal.github.io",
  "http://localhost:3000",
  "http://localhost:5173",
  "http://localhost:8000",
  "http://localhost:8080",
  "http://127.0.0.1:3000",
  "http://127.0.0.1:5173",
  "http://127.0.0.1:8000",
  "http://127.0.0.1:8080",
];

const VALID_ROLES = ["admin", "vistoriador", "revisor"] as const;
const VALID_ACTIONS = ["invite", "accept", "set_role", "disable", "enable", "list"] as const;

type AppRole = (typeof VALID_ROLES)[number];
type Action = (typeof VALID_ACTIONS)[number];

interface RequestBody {
  action: Action;
  email?: string;
  user_id?: string;
  role?: AppRole;
  organization_id?: string;
}

interface ResponseShape {
  ok: boolean;
  data?: unknown;
  error?: string;
}

function corsHeaders(origin: string | null): HeadersInit {
  const allowOrigin = origin && ALLOWED_ORIGINS.includes(origin) ? origin : ALLOWED_ORIGINS[0];
  return {
    "Access-Control-Allow-Origin": allowOrigin,
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type",
    "Access-Control-Allow-Credentials": "true",
    "Vary": "Origin",
  };
}

function jsonResponse(body: ResponseShape, status: number, origin: string | null): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...corsHeaders(origin) },
  });
}

function errorResponse(message: string, status: number, origin: string | null): Response {
  return jsonResponse({ ok: false, error: message }, status, origin);
}

function validateEmail(email: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email);
}

async function getUserFromToken(token: string) {
  const userClient = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: { user }, error } = await userClient.auth.getUser();
  if (error || !user) return null;
  return user;
}

async function getCallerMembership(userClient: ReturnType<typeof createClient>, userId: string) {
  const { data, error } = await userClient
    .from("memberships")
    .select("organization_id, role, status")
    .eq("user_id", userId)
    .eq("status", "active")
    .single();
  if (error || !data) return null;
  return data;
}

async function getActiveAdminCount(serviceClient: ReturnType<typeof createClient>, orgId: string): Promise<number> {
  const { count, error } = await serviceClient
    .from("memberships")
    .select("*", { count: "exact", head: true })
    .eq("organization_id", orgId)
    .eq("role", "admin")
    .eq("status", "active");
  if (error) return 0;
  return count ?? 0;
}

async function auditLog(
  serviceClient: ReturnType<typeof createClient>,
  orgId: string,
  actorId: string,
  action: string,
  entityType: string,
  entityId: string | null,
  newData: Record<string, unknown>,
  oldData: Record<string, unknown> | null = null
) {
  const { error } = await serviceClient.from("audit_logs").insert({
    organization_id: orgId,
    user_id: actorId,
    action,
    entity_type: entityType,
    entity_id: entityId,
    new_data: newData,
    old_data: oldData,
    created_at: new Date().toISOString(),
  });
  if (error) {
    console.warn("Audit log insert failed:", error.message);
  }
}

async function listAllAuthUsers(serviceClient: ReturnType<typeof createClient>): Promise<Array<{ id: string; email: string }>> {
  const allUsers: Array<{ id: string; email: string }> = [];
  const pageSize = 1000;
  let page = 1;

  while (true) {
    const { data, error } = await serviceClient.auth.admin.listUsers({
      page,
      perPage: pageSize,
    });
    if (error || !data?.users?.length) break;
    for (const u of data.users) {
      if (u.email) allUsers.push({ id: u.id, email: u.email });
    }
    if (data.users.length < pageSize) break;
    page++;
  }
  return allUsers;
}

Deno.serve(async (req: Request) => {
  const origin = req.headers.get("Origin");

  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(origin) });
  }

  if (req.method !== "POST") {
    return errorResponse("Método não permitido", 405, origin);
  }

  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) {
    return errorResponse("Token de autorização ausente", 401, origin);
  }
  const token = authHeader.slice(7);

  const user = await getUserFromToken(token);
  if (!user) {
    return errorResponse("Token inválido ou expirado", 401, origin);
  }

  let body: RequestBody;
  try {
    body = await req.json();
  } catch {
    return errorResponse("Corpo da requisição inválido", 400, origin);
  }

  if (!body.action || !VALID_ACTIONS.includes(body.action)) {
    return errorResponse("Ação inválida", 400, origin);
  }

  const userClient = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const serviceClient = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);

  const membership = await getCallerMembership(userClient, user.id);
  if (!membership && body.action !== "accept") {
    return errorResponse("Usuário sem organização ativa", 403, origin);
  }

  const callerOrgId = membership?.organization_id;
  const isCallerAdmin = membership?.role === "admin";

  switch (body.action) {
    case "invite": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem convidar", 403, origin);
      }

      const email = body.email?.trim().toLowerCase();
      const role = body.role;

      if (!email || !validateEmail(email)) {
        return errorResponse("E-mail inválido", 400, origin);
      }
      if (!role || !VALID_ROLES.includes(role)) {
        return errorResponse("Papel inválido", 400, origin);
      }

      // Check if user already has an active membership in ANY organization
      const { data: existingMemberships } = await serviceClient
        .from("memberships")
        .select("user_id, organization_id, status")
        .eq("user_id", (await serviceClient.auth.admin.getUserByEmail(email))?.data?.user?.id ?? "");

      // Better: list users by email via admin API
      const { data: usersByEmail } = await serviceClient.auth.admin.listUsers();
      const targetAuthUser = usersByEmail?.users?.find((u) => u.email?.toLowerCase() === email);

      if (targetAuthUser) {
        // Check for existing membership in this org
        const { data: existingInOrg } = await serviceClient
          .from("memberships")
          .select("id, status, role")
          .eq("user_id", targetAuthUser.id)
          .eq("organization_id", callerOrgId)
          .maybeSingle();

        if (existingInOrg) {
          if (existingInOrg.status !== "pending") {
            return errorResponse("Usuário já possui membership ativo ou inativo nesta organização", 409, origin);
          }
          // Pending invitation exists — update role and resend
          const { error: upsertError } = await serviceClient
            .from("memberships")
            .update({ role, invited_by: user.id, invited_at: new Date().toISOString() })
            .eq("id", existingInOrg.id);
          if (upsertError) {
            return errorResponse("Erro ao atualizar convite pendente", 500, origin);
          }
          await auditLog(serviceClient, callerOrgId, user.id, "invite_reinvite", "membership", existingInOrg.id, { email, role });
          return jsonResponse({ ok: true, data: { message: "Convite reenviado", user_id: targetAuthUser.id } }, 200, origin);
        }

        // Check if user has active membership in a DIFFERENT organization
        const { data: activeElsewhere } = await serviceClient
          .from("memberships")
          .select("id, organization_id")
          .eq("user_id", targetAuthUser.id)
          .eq("status", "active")
          .neq("organization_id", callerOrgId)
          .maybeSingle();

        if (activeElsewhere) {
          return errorResponse("Usuário já possui membership ativo em outra organização", 409, origin);
        }

        // No membership in this org, and no active membership elsewhere — create new
        const { error: membershipError } = await serviceClient.from("memberships").insert({
          user_id: targetAuthUser.id,
          organization_id: callerOrgId,
          role,
          status: "pending",
          invited_by: user.id,
          invited_at: new Date().toISOString(),
        });

        if (membershipError) {
          if (membershipError.code === "23505") {
            return errorResponse("Usuário já possui convite ou membership para esta organização", 409, origin);
          }
          return errorResponse("Erro ao criar membership", 500, origin);
        }

        await auditLog(serviceClient, callerOrgId, user.id, "invite", "membership", targetAuthUser.id, { email, role });
        return jsonResponse({ ok: true, data: { message: "Convite enviado", user_id: targetAuthUser.id } }, 201, origin);
      }

      // User doesn't exist in auth — invite by email
      const { data: inviteData, error: inviteError } = await serviceClient.auth.admin.inviteUserByEmail(email);
      if (inviteError) {
        return errorResponse("Erro ao enviar convite", 500, origin);
      }

      const invitedUser = inviteData.user;
      if (!invitedUser) {
        return errorResponse("Erro ao criar convite", 500, origin);
      }

      const { error: membershipError } = await serviceClient.from("memberships").insert({
        user_id: invitedUser.id,
        organization_id: callerOrgId,
        role,
        status: "pending",
        invited_by: user.id,
        invited_at: new Date().toISOString(),
      });

      if (membershipError) {
        if (membershipError.code === "23505") {
          return errorResponse("Usuário já possui convite ou membership para esta organização", 409, origin);
        }
        return errorResponse("Erro ao criar membership", 500, origin);
      }

      await auditLog(serviceClient, callerOrgId, user.id, "invite", "membership", invitedUser.id, { email, role });
      return jsonResponse({ ok: true, data: { message: "Convite enviado", user_id: invitedUser.id } }, 201, origin);
    }

    case "accept": {
      const { data: pendingMembership, error: membershipError } = await userClient
        .from("memberships")
        .select("id, organization_id, role")
        .eq("user_id", user.id)
        .eq("status", "pending")
        .maybeSingle();

      if (membershipError || !pendingMembership) {
        return errorResponse("Nenhum convite pendente encontrado", 404, origin);
      }

      const { error: updateError } = await serviceClient
        .from("memberships")
        .update({ status: "active", accepted_at: new Date().toISOString() })
        .eq("id", pendingMembership.id);

      if (updateError) {
        return errorResponse("Erro ao aceitar convite", 500, origin);
      }

      await auditLog(serviceClient, pendingMembership.organization_id, user.id, "accept", "membership", pendingMembership.id, { role: pendingMembership.role });
      return jsonResponse({ ok: true, data: { message: "Convite aceito", organization_id: pendingMembership.organization_id } }, 200, origin);
    }

    case "set_role": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem alterar papéis", 403, origin);
      }

      const targetUserId = body.user_id;
      const newRole = body.role;

      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }
      if (!newRole || !VALID_ROLES.includes(newRole)) {
        return errorResponse("Papel inválido", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await userClient
        .from("memberships")
        .select("id, role, status")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Membro não encontrado na organização", 404, origin);
      }

      if (targetMembership.role === "admin" && newRole !== "admin") {
        const adminCount = await getActiveAdminCount(serviceClient, callerOrgId);
        if (adminCount <= 1) {
          return errorResponse("Não é possível remover o último administrador ativo", 409, origin);
        }
      }

      const oldRole = targetMembership.role;
      const { error: updateError } = await serviceClient
        .from("memberships")
        .update({ role: newRole, updated_at: new Date().toISOString() })
        .eq("id", targetMembership.id);

      if (updateError) {
        return errorResponse("Erro ao atualizar papel", 500, origin);
      }

      await auditLog(serviceClient, callerOrgId, user.id, "set_role", "membership", targetMembership.id, { new_role: newRole }, { old_role: oldRole });
      return jsonResponse({ ok: true, data: { message: "Papel atualizado" } }, 200, origin);
    }

    case "disable": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem desativar membros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      if (targetUserId === user.id) {
        const adminCount = await getActiveAdminCount(serviceClient, callerOrgId);
        if (adminCount <= 1) {
          return errorResponse("Não é possível desativar a si mesmo sendo o último administrador", 409, origin);
        }
      }

      const { data: targetMembership, error: targetError } = await userClient
        .from("memberships")
        .select("id, role, status")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Membro não encontrado na organização", 404, origin);
      }

      if (targetMembership.status === "inactive") {
        return errorResponse("Membro já está inativo", 409, origin);
      }

      if (targetMembership.role === "admin") {
        const adminCount = await getActiveAdminCount(serviceClient, callerOrgId);
        if (adminCount <= 1) {
          return errorResponse("Não é possível desativar o último administrador ativo", 409, origin);
        }
      }

      const oldStatus = targetMembership.status;
      const { error: updateError } = await serviceClient
        .from("memberships")
        .update({ status: "inactive", updated_at: new Date().toISOString() })
        .eq("id", targetMembership.id);

      if (updateError) {
        return errorResponse("Erro ao desativar membro", 500, origin);
      }

      await auditLog(serviceClient, callerOrgId, user.id, "disable", "membership", targetMembership.id, { status: "inactive" }, { status: oldStatus });
      return jsonResponse({ ok: true, data: { message: "Membro desativado" } }, 200, origin);
    }

    case "enable": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem ativar membros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await userClient
        .from("memberships")
        .select("id, role, status")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Membro não encontrado na organização", 404, origin);
      }

      if (targetMembership.status === "active") {
        return errorResponse("Membro já está ativo", 409, origin);
      }

      if (targetMembership.status === "pending") {
        return errorResponse("Convite ainda pendente — o usuário deve aceitar primeiro", 409, origin);
      }

      const oldStatus = targetMembership.status;
      const { error: updateError } = await serviceClient
        .from("memberships")
        .update({ status: "active", updated_at: new Date().toISOString() })
        .eq("id", targetMembership.id);

      if (updateError) {
        return errorResponse("Erro ao ativar membro", 500, origin);
      }

      await auditLog(serviceClient, callerOrgId, user.id, "enable", "membership", targetMembership.id, { status: "active" }, { status: oldStatus });
      return jsonResponse({ ok: true, data: { message: "Membro ativado" } }, 200, origin);
    }

    case "list": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem listar membros", 403, origin);
      }

      const { data: memberships, error: listError } = await userClient
        .from("memberships")
        .select("user_id, role, status, invited_at, accepted_at, invited_by")
        .eq("organization_id", callerOrgId)
        .order("created_at", { ascending: true });

      if (listError) {
        return errorResponse("Erro ao listar membros", 500, origin);
      }

      const userIds = memberships.map((m) => m.user_id).filter(Boolean);
      let emailMap: Record<string, string> = {};

      if (userIds.length > 0) {
        const allAuthUsers = await listAllAuthUsers(serviceClient);
        for (const u of allAuthUsers) {
          if (userIds.includes(u.id)) {
            emailMap[u.id] = u.email;
          }
        }
      }

      const { data: profiles } = await userClient
        .from("profiles")
        .select("id, full_name, avatar_url")
        .in("id", userIds);

      const profileMap = new Map((profiles ?? []).map((p) => [p.id, p]));

      const enriched = memberships.map((m) => ({
        user_id: m.user_id,
        email: emailMap[m.user_id] ?? null,
        full_name: profileMap.get(m.user_id)?.full_name ?? null,
        avatar_url: profileMap.get(m.user_id)?.avatar_url ?? null,
        role: m.role,
        status: m.status,
        invited_at: m.invited_at,
        accepted_at: m.accepted_at,
        invited_by: m.invited_by,
      }));

      return jsonResponse({ ok: true, data: enriched }, 200, origin);
    }

    default:
      return errorResponse("Ação não implementada", 400, origin);
  }
});