import { createClient } from "@supabase/supabase-js";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const corsHeaders = (origin: string | null) => ({
  "Access-Control-Allow-Origin": origin || "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
});

const errorResponse = (message: string, status: number, origin: string | null) =>
  new Response(JSON.stringify({ ok: false, error: message }), {
    status,
    headers: { "Content-Type": "application/json", ...corsHeaders(origin) },
  });

const successResponse = (data: any, status: number, origin: string | null) =>
  new Response(JSON.stringify({ ok: true, data }), {
    status,
    headers: { "Content-Type": "application/json", ...corsHeaders(origin) },
  });

const VALID_ROLES = ["admin", "vistoriador", "revisor"];

// Lista todos os usuários do Supabase Auth (paginado)
async function listAllAuthUsers(serviceClient: any) {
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
  const supabaseClient = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: authHeader! } },
  });
  const serviceClient = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);

  // Verifica quem está chamando
  const { data: { user }, error: userError } = await supabaseClient.auth.getUser();
  if (userError || !user) {
    return errorResponse("Não autorizado", 401, origin);
  }

  // Busca a organização ativa do chamador
  const { data: callerMembership } = await supabaseClient
    .from("memberships")
    .select("organization_id, role, status")
    .eq("user_id", user.id)
    .eq("status", "active")
    .maybeSingle();

  const callerOrgId = callerMembership?.organization_id;
  const isCallerAdmin = callerMembership?.role === "admin";

  let body: any = {};
  try {
    body = await req.json();
  } catch {
    // Body vazio ou inválido — não retorna 500, apenas segue sem action
  }
  const action = body.action;

  switch (action) {
    // ---------------------------------------------------------------
    // LIST: membros ativos, pendentes e inativos da organização
    // ---------------------------------------------------------------
    case "list": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem listar membros", 403, origin);
      }
      const { data: members, error } = await supabaseClient
        .from("memberships")
        .select("id, user_id, role, status, invited_by, invited_at, accepted_at, created_at")
        .eq("organization_id", callerOrgId)
        .order("created_at", { ascending: false });

      if (error) return errorResponse(error.message, 500, origin);

      // Não há FK direta entre memberships e profiles (ambas referenciam auth.users),
      // então buscamos os profiles em uma consulta separada e fazemos o merge aqui.
      const userIds = (members || []).map((m: any) => m.user_id);
      const { data: profiles } = await supabaseClient
        .from("profiles")
        .select("id, full_name, email")
        .in("id", userIds);
      const profileMap = new Map((profiles || []).map((p: any) => [p.id, p]));

      const rows = (members || []).map((m: any) => {
        const profile = profileMap.get(m.user_id);
        return {
          id: m.id,
          user_id: m.user_id,
          email: profile?.email || "",
          full_name: profile?.full_name || "",
          role: m.role,
          status: m.status,
          invited_by: m.invited_by,
          invited_at: m.invited_at,
          accepted_at: m.accepted_at,
          created_at: m.created_at,
        };
      });
      return successResponse(rows, 200, origin);
    }

    // ---------------------------------------------------------------
    // LIST_PENDING: apenas solicitações de auto-cadastro pendentes
    // ---------------------------------------------------------------
    case "list_pending": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem listar solicitações pendentes", 403, origin);
      }
      const { data: pendings, error } = await supabaseClient
        .from("memberships")
        .select("id, user_id, role, status, created_at")
        .eq("organization_id", callerOrgId)
        .eq("status", "pending")
        .order("created_at", { ascending: true });

      if (error) return errorResponse(error.message, 500, origin);

      // Não há FK direta entre memberships e profiles — consulta separada + merge
      const userIds = (pendings || []).map((m: any) => m.user_id);
      const { data: profiles } = await supabaseClient
        .from("profiles")
        .select("id, full_name, email")
        .in("id", userIds);
      const profileMap = new Map((profiles || []).map((p: any) => [p.id, p]));

      const rows = (pendings || []).map((m: any) => {
        const profile = profileMap.get(m.user_id);
        return {
          id: m.id,
          user_id: m.user_id,
          email: profile?.email || "",
          full_name: profile?.full_name || "",
          role: m.role,
          status: m.status,
          created_at: m.created_at,
        };
      });
      return successResponse(rows, 200, origin);
    }

    // ---------------------------------------------------------------
    // INVITE: convida um usuário por e-mail (cria auth user + membership pending)
    // ---------------------------------------------------------------
    case "invite": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem convidar membros", 403, origin);
      }

      const { email, role } = body;
      if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) {
        return errorResponse("E-mail inválido", 400, origin);
      }
      if (!role || !VALID_ROLES.includes(role)) {
        return errorResponse("Papel inválido", 400, origin);
      }

      // Verifica se o usuário já existe no auth
      const { data: existingUsers } = await serviceClient.auth.admin.listUsers();
      const targetAuthUser = existingUsers?.users?.find((u: any) => u.email === email);

      if (targetAuthUser) {
        // Usuário já existe — cria membership vinculada
        const { error: membershipError } = await supabaseClient.from("memberships").insert({
          user_id: targetAuthUser.id,
          organization_id: callerOrgId,
          role,
          status: "pending",
          invited_by: user.id,
          invited_at: new Date().toISOString(),
        });
        if (membershipError) return errorResponse(membershipError.message, 500, origin);
        return successResponse({ message: "Usuário vinculado à organização." }, 201, origin);
      }

      // Usuário não existe — convida por e-mail (cria auth user)
      const { data: inviteData, error: inviteError } = await serviceClient.auth.admin.inviteUserByEmail(email);
      if (inviteError) {
        return errorResponse("Erro ao enviar convite", 500, origin);
      }
      const invitedUser = inviteData.user;
      if (!invitedUser) {
        return errorResponse("Erro ao criar convite", 500, origin);
      }

      const { error: membershipError } = await supabaseClient.from("memberships").insert({
        user_id: invitedUser.id,
        organization_id: callerOrgId,
        role,
        status: "pending",
        invited_by: user.id,
        invited_at: new Date().toISOString(),
      });
      if (membershipError) return errorResponse(membershipError.message, 500, origin);

      return successResponse({ message: "Convite enviado." }, 201, origin);
    }

    // ---------------------------------------------------------------
    // SET_ROLE: altera o papel de um membro
    // ---------------------------------------------------------------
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

      const { data: targetMembership, error: targetError } = await supabaseClient
        .from("memberships")
        .select("id, role, status")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Membro não encontrado na organização", 404, origin);
      }

      const { error: updateError } = await supabaseClient
        .from("memberships")
        .update({ role: newRole })
        .eq("id", targetMembership.id);

      if (updateError) return errorResponse(updateError.message, 500, origin);

      return successResponse({ message: "Papel atualizado." }, 200, origin);
    }

    // ---------------------------------------------------------------
    // APPROVE: aprova um cadastro pendente (status → active)
    // ---------------------------------------------------------------
    case "approve": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem aprovar cadastros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await supabaseClient
        .from("memberships")
        .select("id, role, status, organization_id")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .eq("status", "pending")
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Solicitação pendente não encontrada", 404, origin);
      }

      const { error: updateError } = await supabaseClient
        .from("memberships")
        .update({ status: "active", accepted_at: new Date().toISOString() })
        .eq("id", targetMembership.id);

      if (updateError) return errorResponse(updateError.message, 500, origin);

      return successResponse({ message: "Cadastro aprovado com sucesso." }, 200, origin);
    }

    // ---------------------------------------------------------------
    // REJECT: rejeita um cadastro pendente (remove membership e profile)
    // ---------------------------------------------------------------
    case "reject": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem rejeitar cadastros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await supabaseClient
        .from("memberships")
        .select("id, role, status, organization_id")
        .eq("user_id", targetUserId)
        .eq("organization_id", callerOrgId)
        .eq("status", "pending")
        .single();

      if (targetError || !targetMembership) {
        return errorResponse("Solicitação pendente não encontrada", 404, origin);
      }

      // Remove a membership primeiro (devido à FK no profile, se houver)
      const { error: delError } = await supabaseClient
        .from("memberships")
        .delete()
        .eq("id", targetMembership.id);

      if (delError) return errorResponse(delError.message, 500, origin);

      // Remove o profile associado, se existir
      await supabaseClient.from("profiles").delete().eq("id", targetUserId);

      return successResponse({ message: "Cadastro rejeitado e removido." }, 200, origin);
    }

    // ---------------------------------------------------------------
    // DISABLE: desativa um membro (ativa ou inativo → inativo)
    // ---------------------------------------------------------------
    case "disable": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem desativar membros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await supabaseClient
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

      const { error: updateError } = await supabaseClient
        .from("memberships")
        .update({ status: "inactive" })
        .eq("id", targetMembership.id);

      if (updateError) return errorResponse(updateError.message, 500, origin);

      return successResponse({ message: "Membro desativado." }, 200, origin);
    }

    // ---------------------------------------------------------------
    // ENABLE: reativa um membro (inativo ou pendente → active)
    // ---------------------------------------------------------------
    case "enable": {
      if (!callerOrgId || !isCallerAdmin) {
        return errorResponse("Apenas administradores podem reativar membros", 403, origin);
      }

      const targetUserId = body.user_id;
      if (!targetUserId) {
        return errorResponse("user_id obrigatório", 400, origin);
      }

      const { data: targetMembership, error: targetError } = await supabaseClient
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

      const { error: updateError } = await supabaseClient
        .from("memberships")
        .update({ status: "active", accepted_at: new Date().toISOString() })
        .eq("id", targetMembership.id);

      if (updateError) return errorResponse(updateError.message, 500, origin);

      return successResponse({ message: "Membro reativado." }, 200, origin);
    }

    default:
      return errorResponse("Ação desconhecida", 400, origin);
  }
});
